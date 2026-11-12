# Third-Party Notices

This project uses third-party open source components via Swift Package Manager and checked-in developer tooling packages.
The lists below are generated from the SwiftPM `Package.resolved` files, Xcode project package references, and `BuildTools/Package.swift`.
For each dependency, license terms and full copyright notices are available in the linked upstream or package repository.
For the exact versions in use, refer to the Xcode project’s dependency settings and the relevant `Package.resolved` file.
Direct dependencies use exact versions or commit revisions. Transitive dependencies are pinned in `Package.resolved`.
If you update dependencies, update their requirements, resolved files, and the versions below together.

---

## Developer tooling

- **SwiftFormat** (`SwiftFormat`)
  - **Description**: Tool to format and lint Swift source code.
  - **Source**: https://github.com/nicklockwood/SwiftFormat
  - **Pinned version**: `0.64.4`

## Swift Package Manager dependencies

- **Alamofire** (`Alamofire`)
  - **Description**: HTTP networking library written in Swift.
  - **Source**: https://github.com/Alamofire/Alamofire
  - **Pinned version**: `5.12.2`

- **AlamofireNetworkActivityIndicator** (`AlamofireNetworkActivityIndicator`)
  - **Description**: Network activity indicator manager built on top of Alamofire.
  - **Source**: https://github.com/Alamofire/AlamofireNetworkActivityIndicator
  - **Pinned version**: `3.1.0`

- **Emoji-swift** (`Emoji`)
  - **Description**: Emoji utilities for Swift.
  - **Source**: https://github.com/safx/Emoji-Swift
  - **Pinned version**: `0.4.1`

- **Haring** (`Haring`)
  - **Description**: Markdown parsing and rendering library for iOS.
  - **Source (fork used in this project)**: https://github.com/kevincador/Haring
  - **Pinned revision**: `6be308b9ad1280ee368b5821e51ea6a7d8ab61ca`
  - **Upstream project**: https://github.com/DavidLari/Haring

- **HTMLEntities (swift-html-entities)** (`HTMLEntities`)
  - **Description**: HTML entities encoding/decoding for Swift.
  - **Source**: https://github.com/Kitura/swift-html-entities
  - **Pinned version**: `4.0.1`

- **Kingfisher** (`Kingfisher`)
  - **Description**: Pure Swift library for downloading and caching images from the web.
  - **Source**: https://github.com/onevcat/Kingfisher
  - **Pinned version**: `8.14.0`

- **KingfisherWebP** (`KingfisherWebP`)
  - **Description**: WebP decoding and caching for Kingfisher, including animated comment attachments.
  - **Source**: https://github.com/yeatse/KingfisherWebP
  - **Pinned version**: `1.7.3`

- **libwebp-Xcode** (`libwebp`, transitive via KingfisherWebP)
  - **Description**: WebP image encoding and decoding library packaged for Apple platforms.
  - **Source**: https://github.com/SDWebImage/libwebp-Xcode
  - **Pinned version**: `1.6.0`

- **LRUCache** (`LRUCache`)
  - **Description**: LRU (least recently used) cache implementation for Swift.
  - **Source**: https://github.com/nicklockwood/LRUCache
  - **Pinned version**: `1.3.0`

- **Moya** (`Moya`)
  - **Description**: Network abstraction layer over Alamofire.
  - **Source**: https://github.com/Moya/Moya
  - **Pinned version**: `15.0.3`

- **NVActivityIndicatorView** (`NVActivityIndicatorView`)
  - **Description**: Collection of loading indicators for iOS.
  - **Source**: https://github.com/ninjaprox/NVActivityIndicatorView
  - **Pinned version**: `5.2.0`

- **ReactiveSwift** (`ReactiveSwift`)
  - **Description**: Streams of values over time, built on top of Swift.
  - **Source**: https://github.com/ReactiveCocoa/ReactiveSwift
  - **Pinned version**: `6.7.0`

- **Receiver** (`Receiver`)
  - **Description**: Micro framework implementing the Observer pattern.
  - **Source (fork used in this project)**: https://github.com/kevincador/Receiver
  - **Pinned revision**: `0936928adb45df22794690ccc8ab370634136dc0`
  - **Upstream project**: https://github.com/RuiAAPeres/Receiver

- **RxSwift** (`RxSwift`)
  - **Description**: Reactive programming library for Swift based on Rx.
  - **Source**: https://github.com/ReactiveX/RxSwift
  - **Pinned version**: `6.10.2`

- **SFSymbols** (`SFSymbols`)
  - **Description**: Swift access to SF Symbols metadata.
  - **Source (fork used in this project)**: https://github.com/kevincador/SFSymbols
  - **Pinned revision**: `b7d88b020a533ab4eec30144a93ce34aab8081bc`
  - **Upstream project**: https://github.com/simonbs/SFSymbols

- **TinyStorage** (`TinyStorage`)
  - **Description**: Simple key-value storage wrapper for Swift.
  - **Source**: https://github.com/christianselig/TinyStorage
  - **Pinned version**: `2.0.2`

- **toast-swift** (`toast-swift`)
  - **Description**: Toast-style notifications for iOS.
  - **Source**: https://github.com/BastiaanJansen/toast-swift
  - **Pinned version**: `2.1.3`

## Ported code

- **parse-torrent-name**
  - **Description**: File name patterns behind Library Sync's parser (`Rippple/Library Sync/LibrarySyncFileNameParser.swift`), rewritten in Swift.
  - **Source**: https://github.com/divijbindlish/parse-torrent-name
  - **License**: MIT © Divij Bindlish
