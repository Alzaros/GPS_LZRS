# valhalla_router

Local Flutter plugin that runs [Valhalla](https://github.com/valhalla/valhalla) 3.6.3 on the iPhone.

It uses two parts of [valhalla-mobile](https://github.com/Rallista/valhalla-mobile) 0.6.6 (MIT, see
`ios/valhalla_router/LICENSE-valhalla-mobile.md`): the prebuilt engine (`valhalla-wrapper.xcframework`, a Swift
Package Manager binary target) and its Objective-C++ bridge (`ios/valhalla_router/Sources/ValhallaObjc`, copied
unchanged). The bundled `tzdata.tar` (IANA time zone database) and `default.json` (Valhalla default config) come
from the same release; the tzdata archive was repacked without macOS metadata files.

Run `tool/fetch_valhalla_engine.sh` once before building for iOS: it downloads the xcframework into
`ios/valhalla_router/Frameworks/` (not in git).

The routing tiles (`valhalla_tiles.tar`) are not in git: the iOS build workflow downloads them from the
`routing-tiles` release and copies them into `Runner.app`. See `.github/workflows/routing-tiles.yml`.
