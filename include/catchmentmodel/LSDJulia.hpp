#ifndef LSD_JULIA_HPP
#define LSD_JULIA_HPP

namespace LSDJulia
{
struct Fields
{
  int rows;
  int columns;
  int spatial;
  int suspended;
  double spacing;
  double timestep;
  double gravity;
  double roughness;
  double threshold;
  double edgeslope;
  double froude;
  double *elevation;
  double *water;
  double *qx;
  double *qy;
  double *qxs;
  double *qys;
  double *sediment;
  double *velocity;
  double *manning;
  int *scan;
};

bool juliaEnabled();
void routeFlow(const Fields &fields);
double updateDepth(const Fields &fields);
}

#endif
