// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import SDSCore
import SwiftUI

private func P(_ key: String) -> String { trLabel("AccountPictureDialog", key) }

extension AppModel {
    func loadPicture() { picture = session?.account.name.flatMap { pictures.picture(of: $0) } }

    /// Asks for a file, then which part of it to use.
    func choosePicture() {
        guard let name = session?.account.name else { return }
        let panel = NSOpenPanel()
        panel.message = tr("MainForm", "ChoosePicture.Label", name)
        panel.allowedContentTypes = [.image]
        panel.directoryURL = .picturesDirectory
        guard panel.runModal() == .OK, let file = panel.url else { return }
        choosePart(of: file)
    }
    func choosePart(of file: URL) {
        do {
            let (image, canTurn) = try AccountPictures.read(file)
            present { PictureSheet(model: self, account: $0.account.name ?? "", file: file, image: image, canTurn: canTurn) }
        } catch { problem = tr("MainForm", "PictureCouldNotUsed.Message", error.localizedDescription) }
    }
    func removePicture() {
        do { try pictures.remove(session?.account.name ?? "") } catch { problem = error.localizedDescription }
        loadPicture()
    }
}

struct PictureButtons: View {
    let model: AppModel
    var body: some View {
        Group {
            Button(ellipsis(trLabel("MainForm", "ChangePictureToolStripMenuItem.Text")), systemImage: "person.crop.circle.badge.plus") { model.choosePicture() }
            Button(trLabel("MainForm", "RemovePictureToolStripMenuItem.Text"), systemImage: "person.crop.circle.badge.minus") { model.removePicture() }.disabled(model.picture == nil)
        }
        .disabled(!model.isOpen || model.isAsking)
    }
}

/// The picture of an account, or its initials.
struct AccountPictureView: View {
    let account: String
    let picture: CGImage?
    let size: CGFloat

    var body: some View {
        Group {
            if let picture { Image(decorative: picture, scale: 1).resizable() } else {
                Text(AccountPictures.initials(account)).font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: size, height: size)
                    .background(Color(nsColor: .systemGray).mix(with: .black, by: 0.25))
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .accessibilityHidden(true)
    }

    /// Toolbars and menus take only plain images.
    @MainActor static func icon(_ picture: CGImage) -> Image {
        let size = NSSize(width: 22, height: 22)
        return Image(nsImage: NSImage(size: size, flipped: false) { area in
            NSBezierPath(ovalIn: area).addClip()
            NSImage(cgImage: picture, size: size).draw(in: area)
            return true
        })
    }
}

/// Moves and zooms a picture until the right part is in the circle.
struct PictureSheet: View {
    let model: AppModel, account: String, file: URL
    @State var image: CGImage
    let canTurn: Bool
    @State private var crop: PictureCrop
    @State private var isUpright = true
    @State private var dragged = CGSize.zero
    @State private var pinched = 1.0
    @FocusState private var isFocused: Bool
    private let side: CGFloat = 300

    init(model: AppModel, account: String, file: URL, image: CGImage, canTurn: Bool) {
        (self.model, self.account, self.file, self.canTurn) = (model, account, file, canTurn)
        _image = State(initialValue: image)
        _crop = State(initialValue: PictureCrop(size: CGSize(width: image.width, height: image.height)))
    }

    var body: some View {
        SheetFrame(title: P("Form.Text"), button: P("btnOk.Text"), width: 420) {
            try model.pictures.save(image, crop, for: account)
            model.loadPicture()
        } content: {
            VStack(spacing: 14) {
                Text(tr("AccountPictureDialog", "lblLead.Text")).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                view
                HStack {
                    Text(P("lblZoom.Text")).accessibilityHidden(true)
                    Slider(value: zoom, in: PictureCrop.zooms) { Text(P("lblZoom.Text")) }.labelsHidden()
                }
                if canTurn { Toggle(P("chkUpright.Text"), isOn: $isUpright).onChange(of: isUpright) { turn() } }
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)
        }
        .onAppear { isFocused = true }
    }

    private var zoom: Binding<Double> { Binding { crop.zoom } set: { crop.set(zoom: $0) } }

    private var view: some View {
        Canvas { context, size in
            let scale = size.width / crop.part.width
            context.draw(Image(decorative: image, scale: 1), in: CGRect(x: -crop.part.minX * scale, y: -crop.part.minY * scale, width: crop.size.width * scale, height: crop.size.height * scale))
            // Only the circle will be seen.
            var outside = Path(CGRect(origin: .zero, size: size))
            outside.addEllipse(in: CGRect(origin: .zero, size: size))
            context.fill(outside, with: .color(.black.opacity(0.5)), style: FillStyle(eoFill: true))
            context.stroke(Path(ellipseIn: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)), with: .color(isFocused ? .accentColor : .white), lineWidth: isFocused ? 3 : 1)
        }
        .frame(width: side, height: side)
        .contentShape(.rect)
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled() // the circle shows it
        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
            move(x: dragged.width - value.translation.width, y: dragged.height - value.translation.height)
            dragged = value.translation
        }.onEnded { _ in dragged = .zero })
        .gesture(MagnifyGesture().onChanged { value in
            crop.set(zoom: crop.zoom * value.magnification / pinched)
            pinched = value.magnification
        }.onEnded { _ in pinched = 1 })
        .background(WheelReader { crop.set(zoom: crop.zoom + $0) })
        .onMoveCommand { direction in
            switch direction {
            case .left: move(x: -10, y: 0)
            case .right: move(x: 10, y: 0)
            case .up: move(x: 0, y: -10)
            case .down: move(x: 0, y: 10)
            @unknown default: break
            }
        }
        .accessibilityElement()
        .accessibilityLabel(P("picCrop.AccessibleName"))
        .accessibilityAddTraits(.isImage)
    }

    private func move(x: CGFloat, y: CGFloat) { crop.move(x: x / side, y: y / side) }

    private func turn() {
        guard let new = try? AccountPictures.read(file, isUpright: isUpright).image else { return }
        let zoom = crop.zoom
        image = new
        crop = PictureCrop(size: CGSize(width: new.width, height: new.height))
        crop.set(zoom: zoom)
    }
}

/// Tells how far the wheel was turned over a view.
private struct WheelReader: NSViewRepresentable {
    let turned: (Double) -> Void

    final class Reader: NSView {
        var turned: (Double) -> Void = { _ in }
        private var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, event.window === window, bounds.contains(convert(event.locationInWindow, from: nil)) else { return event }
                turned(event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1))
                return nil
            }
        }
    }
    func makeNSView(context: Context) -> Reader { Reader() }
    func updateNSView(_ view: Reader, context: Context) { view.turned = turned }
}
