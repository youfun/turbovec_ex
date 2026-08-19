# `turbovec_nif`

Rustler crate loaded as `Turbovec.Native`.

Wraps crates.io `turbovec 1.0` `IdMapIndex` behind a `ResourceArc<RwLock<_>>`.
Exports the IdMapIndex surface used by `Turbovec.Native`, including persistence and calibration.
See the repo-root `PLAN.md`.
