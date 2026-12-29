//
//  CommentGIFView.swift
//  Rippple
//
//  Created by Kevin Cador on 16/09/2026.
//  Copyright © Trakt. All rights reserved.
//

import Kingfisher
import KingfisherWebP
import LRUCache
import UIKit

/// An attachment shared by discussions and compact comment previews.
final class CommentGIFView: UIView {
    var onHeightChanged: (() -> Void)?

    /// Trakt often reports GIFs as 0×0, so sizes seen once are kept: a row scrolled back into view keeps its height while its GIF reloads.
    private static let imageSizeCache = LRUCache<URL, CGSize>(countLimit: 500)

    private let imageView = AnimatedImageView()
    private let statusButton = UIButton(type: .custom)
    private var attachmentURL: URL?
    private var isSpoilerBlurred = false
    private var requestIdentifier = UUID()
    private var heightConstraint: NSLayoutConstraint?
    private var isCompact = false
    private var maximumHeight: CGFloat = 280
    private var isLoading = false
    private var isConfiguring = false
    /// Set when the size was unknown at display time: the row keeps the default box and the GIF fits inside it.
    private var keepsPlaceholderSize = false
    private let compactPlaceholderSize: CGFloat = 96
    private let fullPlaceholderSize = CGSize(width: 176, height: 132)
    private var placeholderImageSize: CGSize?
    private var imageSize = CGSize(width: 4, height: 3)

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.layer.cornerRadius = ViewRadius.medium.rawValue
        imageView.layer.cornerCurve = .continuous
        imageView.backgroundColor = .secondarySystemFill
        imageView.isAccessibilityElement = true
        imageView.accessibilityLabel = String(localized: "Attached GIF")
        addSubview(imageView)

        statusButton.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(pointSize: 18, weight: .medium), forImageIn: .normal)
        statusButton.tintColor = .secondaryLabel
        statusButton.backgroundColor = .secondarySystemFill
        statusButton.layer.cornerRadius = ViewRadius.medium.rawValue
        statusButton.layer.cornerCurve = .continuous
        statusButton.clipsToBounds = true
        statusButton.isAccessibilityElement = true
        statusButton.addTarget(self, action: #selector(retryLoading), for: .touchUpInside)
        addSubview(statusButton)

        NotificationCenter.default.addObserver(self,
                                               selector: #selector(reduceMotionChanged),
                                               name: UIAccessibility.reduceMotionStatusDidChangeNotification,
                                               object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    func install(after label: UILabel, compact: Bool) {
        guard let stack = label.superview as? UIStackView,
              let index = stack.arrangedSubviews.firstIndex(of: label) else { return }
        isCompact = compact
        maximumHeight = compact ? 64 : 280
        translatesAutoresizingMaskIntoConstraints = false
        if compact {
            stack.removeArrangedSubview(label)
            label.removeFromSuperview()
            let bodyStack = UIStackView(arrangedSubviews: [label, self])
            bodyStack.axis = .horizontal
            bodyStack.alignment = .bottom
            bodyStack.spacing = 8
            stack.insertArrangedSubview(bodyStack, at: index)
            let width = widthAnchor.constraint(equalToConstant: compactPlaceholderSize)
            width.priority = UILayoutPriority(999)
            width.isActive = true
        } else {
            stack.insertArrangedSubview(self, at: index + 1)
        }
        activateHeightConstraint()
    }

    func install(in container: UIView) {
        isCompact = false
        maximumHeight = 280
        translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(self)
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: container.topAnchor),
            leadingAnchor.constraint(equalTo: container.leadingAnchor),
            trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        activateHeightConstraint()
    }

    private func activateHeightConstraint() {
        let height = heightAnchor.constraint(equalToConstant: isCompact ? compactPlaceholderSize : maximumHeight)
        height.priority = .defaultHigh
        height.isActive = true
        heightConstraint = height
        if !isCompact {
            heightAnchor.constraint(lessThanOrEqualToConstant: maximumHeight).isActive = true
        }
        setContentCompressionResistancePriority(.required, for: .vertical)
        isHidden = true
    }

    private var showsLargePlaceholder: Bool {
        return isLoading || statusButton.isUserInteractionEnabled
    }

    /// Ties the height to the width so a self-sizing cell is measured right on its first pass, not corrected once on screen.
    private func updateHeightConstraint() {
        guard !isCompact, let current = heightConstraint else { return }
        let aspectSize = keepsPlaceholderSize
            ? placeholderImageSize
            : imageView.isHidden ? (showsLargePlaceholder ? placeholderImageSize : nil) : imageSize
        let updated: NSLayoutConstraint
        if let aspectSize = aspectSize, aspectSize.width > 0, aspectSize.height > 0 {
            let ratio = aspectSize.height / aspectSize.width
            guard current.secondAnchor == nil || abs(current.multiplier - ratio) > 0.001 else { return }
            updated = heightAnchor.constraint(equalTo: widthAnchor, multiplier: ratio)
        } else {
            let height = showsLargePlaceholder ? fullPlaceholderSize.height : 44
            guard current.secondAnchor != nil || abs(current.constant - height) > 0.5 else { return }
            updated = heightAnchor.constraint(equalToConstant: height)
        }
        updated.priority = .defaultHigh
        current.isActive = false
        updated.isActive = true
        heightConstraint = updated
        guard !isConfiguring else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.onHeightChanged?()
        }
    }

    func configure(with model: CommentModel) {
        defer { setNeedsLayout() }
        let comment = model.comment
        guard let gif = comment.gif, !gif.url.isEmpty else {
            reset()
            return
        }
        guard !comment.isFiltered, !comment.user.isBlocked else {
            reset()
            return
        }
        configure(gif: gif, isSpoilerBlurred: model.hidesCommentMedia)
    }

    func configure(gif: CommentGIF, isSpoilerBlurred: Bool) {
        isConfiguring = true
        defer {
            isConfiguring = false
            setNeedsLayout()
        }
        guard let url = URL(string: gif.url), url.scheme?.lowercased() == "https", url.host != nil else {
            reset()
            isHidden = false
            showPlaceholder(symbol: "exclamationmark.triangle", accessibilityLabel: String(localized: "GIF unavailable"))
            return
        }
        guard attachmentURL != url || self.isSpoilerBlurred != isSpoilerBlurred else { return }
        reset()
        isHidden = false
        attachmentURL = url
        self.isSpoilerBlurred = isSpoilerBlurred
        if let width = gif.width, let height = gif.height,
           width.isFinite, height.isFinite, width > 0, height > 0 {
            let aspectRatio = height / width
            if aspectRatio.isFinite, aspectRatio > 0 {
                placeholderImageSize = CGSize(width: width, height: height)
            }
        }
        if placeholderImageSize == nil {
            placeholderImageSize = CommentGIFView.imageSizeCache.value(forKey: url)
        }
        if placeholderImageSize == nil, !isCompact {
            placeholderImageSize = fullPlaceholderSize
            keepsPlaceholderSize = true
        }
        loadImage()
    }

    func reset() {
        isLoading = false
        updateLoadingPulse()
        requestIdentifier = UUID()
        imageView.kf.cancelDownloadTask()
        imageView.stopAnimating()
        imageView.image = nil
        imageView.isHidden = true
        attachmentURL = nil
        isSpoilerBlurred = false
        placeholderImageSize = nil
        keepsPlaceholderSize = false
        imageSize = CGSize(width: 4, height: 3)
        statusButton.setImage(nil, for: .normal)
        statusButton.isUserInteractionEnabled = false
        statusButton.accessibilityHint = nil
        statusButton.accessibilityTraits = .image
        statusButton.accessibilityLabel = nil
        statusButton.isHidden = true
        isHidden = true
    }

    private func showPlaceholder(symbol: String?, accessibilityLabel: String, canRetry: Bool = false) {
        isLoading = symbol == nil
        updateLoadingPulse()
        statusButton.setImage(symbol.flatMap { UIImage(systemName: $0) }, for: .normal)
        statusButton.isUserInteractionEnabled = canRetry
        statusButton.accessibilityTraits = canRetry ? .button : .image
        statusButton.accessibilityHint = canRetry ? String(localized: "Double-tap to retry loading the GIF.") : nil
        statusButton.accessibilityLabel = accessibilityLabel
        statusButton.isHidden = false
        updateHeightConstraint()
        setNeedsLayout()
    }

    private func updateLoadingPulse() {
        statusButton.layer.removeAnimation(forKey: "loadingPulse")
        guard isLoading, window != nil, !UIAccessibility.isReduceMotionEnabled else { return }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = 0.45
        pulse.duration = 0.85
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        statusButton.layer.add(pulse, forKey: "loadingPulse")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateLoadingPulse()
    }

    @objc private func retryLoading() {
        guard statusButton.isUserInteractionEnabled, attachmentURL != nil else { return }
        loadImage()
    }

    private func loadImage() {
        guard let url = attachmentURL else { return }
        let requestIdentifier = UUID()
        self.requestIdentifier = requestIdentifier
        imageView.isHidden = true
        showPlaceholder(symbol: nil, accessibilityLabel: String(localized: "Loading GIF"))

        // Spoiler GIFs show a blurred still frame; blurring every animated frame would be costly.
        let isBlurred = isSpoilerBlurred
        let loadsStillFrame = isBlurred || UIAccessibility.isReduceMotionEnabled
        imageView.accessibilityLabel = isBlurred ? String(localized: "Blurred GIF. Open comment to view spoiler.") : String(localized: "Attached GIF")
        imageView.setGIF(url: url, stillFrame: loadsStillFrame, blurred: isBlurred) { [weak self] result in
            guard let self = self, self.requestIdentifier == requestIdentifier else { return }
            switch result {
            case .success(let value):
                self.isLoading = false
                self.updateLoadingPulse()
                self.imageSize = value.image.size
                if value.image.size.width > 0, value.image.size.height > 0 {
                    CommentGIFView.imageSizeCache.setValue(value.image.size, forKey: url)
                }
                self.statusButton.isHidden = true
                self.imageView.isHidden = false
                self.updateHeightConstraint()
                self.setNeedsLayout()
            case .failure:
                self.showPlaceholder(symbol: "exclamationmark.triangle", accessibilityLabel: String(localized: "GIF couldn’t load"), canRetry: true)
            }
        }
    }

    @objc private func reduceMotionChanged() {
        requestIdentifier = UUID()
        imageView.kf.cancelDownloadTask()
        imageView.stopAnimating()
        imageView.image = nil
        loadImage()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !isHidden, bounds.width > 0, imageSize.width > 0, imageSize.height > 0 else { return }
        let preferredPlaceholderSize: CGSize
        if isCompact {
            let side: CGFloat = showsLargePlaceholder ? compactPlaceholderSize : 64
            preferredPlaceholderSize = CGSize(width: side, height: side)
        } else {
            preferredPlaceholderSize = showsLargePlaceholder ? fullPlaceholderSize : CGSize(width: 64, height: 44)
        }
        let placeholderImageSize = showsLargePlaceholder ? placeholderImageSize : nil
        let layoutImageSize = imageView.isHidden ? (placeholderImageSize ?? imageSize) : imageSize
        let scale = min(bounds.width / layoutImageSize.width, min(bounds.height, maximumHeight) / layoutImageSize.height)
        let size = CGSize(width: layoutImageSize.width * scale, height: layoutImageSize.height * scale)
        let alignsRight = isCompact != (effectiveUserInterfaceLayoutDirection == .rightToLeft)
        let x = alignsRight ? bounds.width - size.width : 0
        let y = isCompact ? bounds.height - size.height : 0
        imageView.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        let placeholderSize = placeholderImageSize != nil ? size : CGSize(width: min(bounds.width, preferredPlaceholderSize.width), height: min(bounds.height, preferredPlaceholderSize.height))
        let placeholderX = alignsRight ? bounds.width - placeholderSize.width : 0
        let placeholderY = isCompact ? bounds.height - placeholderSize.height : 0
        statusButton.frame = CGRect(origin: CGPoint(x: placeholderX, y: placeholderY), size: placeholderSize)
    }
}

extension AnimatedImageView {
    func setGIF(url: URL,
                stillFrame: Bool,
                blurred: Bool = false,
                completion: (@Sendable (Result<RetrieveImageResult, KingfisherError>) -> Void)? = nil) {
        autoPlayAnimatedImage = stillFrame == false
        let processor: ImageProcessor = blurred
            ? WebPProcessor.default |> BlurImageProcessor(blurRadius: 24)
            : WebPProcessor.default
        var options: KingfisherOptionsInfo = [
            .processor(processor),
            .cacheSerializer(WebPSerializer.default)
        ]
        if stillFrame {
            options.append(.onlyLoadFirstFrame)
        }
        let resource = KF.ImageResource(downloadURL: url, cacheKey: url.absoluteString + (stillFrame ? "#still" : ""))
        kf.setImage(with: resource, options: options, completionHandler: completion)
    }
}
