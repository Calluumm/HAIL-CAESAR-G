CXX := g++ # This is the main compiler
# CC := clang --analyze # and comment out the linker last line for sanity
GITREV = -D'GIT_REVISION="$(shell git log --pretty=format:'%h' -n 1)"'
SRCDIR := src
BUILDDIR := build/native
TARGET := bin/HAIL-CAESAR.exe
optflags ?= -O3
julia ?= 0
juliabin ?= julia

SRCEXT := cpp
SOURCES := $(shell find $(SRCDIR) -type f -name *.$(SRCEXT))
OBJECTS := $(patsubst $(SRCDIR)/%,$(BUILDDIR)/%,$(SOURCES:.$(SRCEXT)=.o))
CFLAGS := -g $(optflags) -std=c++11 -fopenmp $(GITREV) -DOMP_COMPILE_FOR_PARALLEL -MMD -MP
LIB := -fopenmp
INC := -I include

ifeq ($(julia),1)
juliadir := $(shell $(juliabin) --startup-file=no -e 'print(abspath(Sys.BINDIR, ".."))')
ifeq ($(juliadir),)
$(error Julia was not found; set juliabin=/path/to/julia)
endif
BUILDDIR := build/julia
TARGET := bin/HAIL-CAESAR-julia.exe
OBJECTS := $(patsubst $(SRCDIR)/%,$(BUILDDIR)/%,$(SOURCES:.$(SRCEXT)=.o))
INC += -I$(juliadir)/include/julia
CFLAGS += -fPIC -DHAIL_JULIA -DHAIL_JULIA_PROJECT='"$(abspath julia)"' \
          -DHAIL_JULIA_SOURCE='"\"$(abspath julia/HailKernels.jl)\""'
LIB += -L$(juliadir)/lib -Wl,--export-dynamic \
       -Wl,-rpath,$(juliadir)/lib -Wl,-rpath,$(juliadir)/lib/julia -ljulia
endif

$(TARGET): $(OBJECTS)
	@echo " Linking..."
	@echo " $(CXX) $^ -o $(TARGET) $(LIB)"; $(CXX) $^ -o $(TARGET) $(LIB)

$(BUILDDIR)/%.o: $(SRCDIR)/%.$(SRCEXT)
	@mkdir -p bin
	@mkdir -p $(BUILDDIR)/topotools
	@mkdir -p $(BUILDDIR)/catchmentmodel
	@echo " $(CXX) $(CFLAGS) $(INC) -c -o $@ $<"; $(CXX) $(CFLAGS) $(INC) -c -o $@ $<

clean:
	@echo " Cleaning...";
	$(RM) $(OBJECTS) $(OBJECTS:.o=.d) $(TARGET)

# Tests
tester:
	$(CXX) $(CFLAGS) test/tester.cpp $(INC) $(LIB) -o bin/tester

# Spikes
ticket:
	$(CXX) $(CFLAGS) spikes/ticket.cpp $(INC) $(LIB) -o bin/ticket

.PHONY: clean

-include $(OBJECTS:.o=.d)
