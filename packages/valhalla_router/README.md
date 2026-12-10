# valhalla_router

Local Flutter plugin that runs [Valhalla](https://github.com/valhalla/valhalla) on the iPhone through
[valhalla-mobile](https://github.com/Rallista/valhalla-mobile) (Swift Package Manager, prebuilt xcframework).

The routing tiles (`valhalla_tiles.tar`) are not in git: the iOS build workflow downloads them from the
`routing-tiles` release and copies them into `Runner.app`. See `.github/workflows/routing-tiles.yml`.
