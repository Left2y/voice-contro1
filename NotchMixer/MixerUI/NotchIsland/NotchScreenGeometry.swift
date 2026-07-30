import AppKit
import CoreGraphics

struct NotchScreenGeometry: Equatable, Sendable {
    let notchWidth: CGFloat
    let notchHeight: CGFloat
    let hasPhysicalNotch: Bool

    static func resolve(
        frameWidth: CGFloat,
        safeAreaTop: CGFloat,
        leftAuxiliaryWidth: CGFloat,
        rightAuxiliaryWidth: CGFloat,
        visibleMenuBarHeight: CGFloat,
        statusBarThickness: CGFloat
    ) -> NotchScreenGeometry {
        if safeAreaTop > 0 {
            let measuredWidth = frameWidth - leftAuxiliaryWidth - rightAuxiliaryWidth
            let hasReliableWidth = leftAuxiliaryWidth > 0
                && rightAuxiliaryWidth > 0
                && measuredWidth >= 120
            return NotchScreenGeometry(
                notchWidth: hasReliableWidth ? measuredWidth : 200,
                notchHeight: safeAreaTop,
                hasPhysicalNotch: true
            )
        }

        let fallbackHeight = visibleMenuBarHeight > 0
            ? visibleMenuBarHeight
            : max(statusBarThickness, 24)
        return NotchScreenGeometry(
            notchWidth: 148,
            notchHeight: fallbackHeight,
            hasPhysicalNotch: false
        )
    }

    @MainActor
    static func detect(on screen: NSScreen?) -> NotchScreenGeometry {
        guard let screen else {
            return resolve(
                frameWidth: 0,
                safeAreaTop: 0,
                leftAuxiliaryWidth: 0,
                rightAuxiliaryWidth: 0,
                visibleMenuBarHeight: 0,
                statusBarThickness: NSStatusBar.system.thickness
            )
        }

        return resolve(
            frameWidth: screen.frame.width,
            safeAreaTop: screen.safeAreaInsets.top,
            leftAuxiliaryWidth: screen.auxiliaryTopLeftArea?.width ?? 0,
            rightAuxiliaryWidth: screen.auxiliaryTopRightArea?.width ?? 0,
            visibleMenuBarHeight: screen.frame.maxY - screen.visibleFrame.maxY,
            statusBarThickness: NSStatusBar.system.thickness
        )
    }
}

enum NotchIslandVisibility {
    static func shouldShow(
        geometry: NotchScreenGeometry,
        isSessionLocked: Bool
    ) -> Bool {
        geometry.hasPhysicalNotch && !isSessionLocked
    }
}

@MainActor
enum NotchDisplaySelector {
    static func targetScreen(from screens: [NSScreen] = NSScreen.screens) -> NSScreen? {
        screens.first(where: { screen in
            screen.safeAreaInsets.top > 0 && isBuiltIn(screen)
        })
            ?? screens.first(where: { $0.safeAreaInsets.top > 0 })
            ?? NSScreen.main
            ?? screens.first
    }

    private static func isBuiltIn(_ screen: NSScreen) -> Bool {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let number = screen.deviceDescription[key] as? NSNumber else { return false }
        return CGDisplayIsBuiltin(CGDirectDisplayID(number.uint32Value)) != 0
    }
}

enum NotchDisplayAnchor {
    static func horizontalCenter(
        screenFrame: CGRect,
        leftAuxiliaryArea: CGRect?,
        rightAuxiliaryArea: CGRect?
    ) -> CGFloat {
        guard let leftAuxiliaryArea,
              let rightAuxiliaryArea,
              leftAuxiliaryArea.maxX < rightAuxiliaryArea.minX,
              leftAuxiliaryArea.maxX >= screenFrame.minX,
              rightAuxiliaryArea.minX <= screenFrame.maxX else {
            return screenFrame.midX
        }

        return (leftAuxiliaryArea.maxX + rightAuxiliaryArea.minX) / 2
    }

    @MainActor
    static func horizontalCenter(on screen: NSScreen) -> CGFloat {
        horizontalCenter(
            screenFrame: screen.frame,
            leftAuxiliaryArea: screen.auxiliaryTopLeftArea,
            rightAuxiliaryArea: screen.auxiliaryTopRightArea
        )
    }
}
