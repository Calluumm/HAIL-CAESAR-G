#include "catchmentmodel/LSDJulia.hpp"

#include <cstdlib>
#include <cstring>
#include <iostream>

#ifdef HAIL_JULIA
#include <julia.h>
JULIA_DEFINE_FAST_TLS
#endif

namespace LSDJulia
{
bool juliaEnabled()
{
  static const bool enabled = [] {
    const char *backend = std::getenv("HAIL_BACKEND");
    if (!backend || std::strcmp(backend, "native") == 0) return false;
    if (std::strcmp(backend, "julia") != 0)
    {
      std::cerr << "HAIL_BACKEND must be native or julia." << std::endl;
      std::exit(EXIT_FAILURE);
    }
#ifdef HAIL_JULIA
    return true;
#else
    std::cerr << "Julia support was not built. Rebuild with make julia=1."
              << std::endl;
    std::exit(EXIT_FAILURE);
#endif
  }();
  return enabled;
}

#ifdef HAIL_JULIA
namespace
{
void checkJulia()
{
  jl_value_t *error = jl_exception_occurred();
  if (!error) return;
  const char *type = jl_typeof_str(error);
  jl_value_t *message = jl_call1(jl_get_function(jl_base_module, "string"), error);
  std::cerr << "Julia acceleration failed: "
            << (message && jl_is_string(message) ? jl_string_ptr(message) : type)
            << std::endl;
  std::exit(EXIT_FAILURE);
}

jl_module_t *initialiseJulia()
{
  static jl_module_t *module = [] {
    jl_options.opt_level = 3;
    jl_init();
    std::atexit([] { jl_atexit_hook(0); });
    jl_eval_string("import Pkg; Pkg.activate(raw\"" HAIL_JULIA_PROJECT
                   "\"); Base.include(Main, " HAIL_JULIA_SOURCE ")");
    checkJulia();
    jl_module_t *loaded = reinterpret_cast<jl_module_t *>(
      jl_get_global(jl_main_module, jl_symbol("HailKernels")));
    if (!loaded)
    {
      std::cerr << "Julia acceleration module was not loaded." << std::endl;
      std::exit(EXIT_FAILURE);
    }
    return loaded;
  }();
  return module;
}

double callJulia(const char *name, const Fields &fields)
{
  jl_module_t *module = initialiseJulia();
  jl_function_t *function = jl_get_function(module, name);
  if (!function)
  {
    std::cerr << "Julia acceleration entry point is missing: " << name << std::endl;
    std::exit(EXIT_FAILURE);
  }
  jl_value_t *argument = jl_box_voidpointer(const_cast<Fields *>(&fields));
  JL_GC_PUSH1(&argument);
  jl_value_t *result = jl_call1(function, argument);
  checkJulia();
  if (!result || !jl_typeis(result, jl_float64_type))
  {
    std::cerr << "Julia acceleration returned a non-Float64 result: " << name
              << std::endl;
    std::exit(EXIT_FAILURE);
  }
  const double value = jl_unbox_float64(result);
  JL_GC_POP();
  return value;
}
}
#endif

void routeFlow(const Fields &fields)
{
#ifdef HAIL_JULIA
  callJulia("routeFromC", fields);
#else
  std::cerr << "Julia routing requested without Julia support." << std::endl;
  std::exit(EXIT_FAILURE);
#endif
}

double updateDepth(const Fields &fields)
{
#ifdef HAIL_JULIA
  return callJulia("depthFromC", fields);
#else
  std::cerr << "Julia depth update requested without Julia support." << std::endl;
  std::exit(EXIT_FAILURE);
#endif
}
}
