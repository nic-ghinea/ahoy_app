/// Angle helpers. Headings are compass-style degrees: 0 = forward/up,
/// increasing clockwise.
library;

/// Wraps to [0, 360).
double wrap360(double deg) => deg % 360.0;

/// Wraps to [-180, 180).
double wrap180(double deg) => ((deg + 180.0) % 360.0) - 180.0;
