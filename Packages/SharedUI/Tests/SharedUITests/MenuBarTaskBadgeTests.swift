import CoreGraphics
import TasksKit
import Testing

@testable import SharedUI

/// The badge with the number of tasks on the menu bar icon (#930): what it shows, in which color, and its drawing.
@Suite struct MenuBarTaskBadgeTests {
    private let icon = CGSize(width: 18, height: 18)
    /// The button of a square status item: as wide as the menu bar is thick.
    private let canvas = CGSize(width: 22, height: 22)

    private func badge(
        today: Int = 0, overdue: Int = 0, _ authorization: BadgeAuthorization = .allowed
    ) -> MenuBarTaskBadge? {
        MenuBarTaskBadge.make(today: today, overdue: overdue, authorization: authorization)
    }

    @Test func nothingDueShowsNoBadge() {
        #expect(badge() == nil)
    }

    @Test func onlyTodayIsBlue() {
        #expect(badge(today: 3) == MenuBarTaskBadge(count: 3, tone: .today))
    }

    @Test func anyOverdueTaskMakesItRed() {
        #expect(badge(today: 2, overdue: 1) == MenuBarTaskBadge(count: 3, tone: .overdue))
        #expect(badge(overdue: 4) == MenuBarTaskBadge(count: 4, tone: .overdue))
    }

    @Test func theCountIsTheOneOfTheDockBadge() {
        #expect(badge(today: 5, overdue: 2)?.count == 7)
    }

    @Test func followsTheSwitchOfTheDockBadge() {
        #expect(badge(today: 3, .denied) == nil)
        #expect(badge(today: 3, .notRequested) == nil)
        #expect(badge(today: 3, .allowed) != nil)
    }

    @Test func largeCountsAreShortened() {
        #expect(MenuBarTaskBadge(count: 7, tone: .today).label == "7")
        #expect(MenuBarTaskBadge(count: 99, tone: .today).label == "99")
        #expect(MenuBarTaskBadge(count: 100, tone: .today).label == "99+")
    }

    @Test func colorsAreNote62BlueAndRed() {
        #expect(MenuBarTaskBadge.Tone.today.rgb == [0x1F, 0x6F, 0xEB])
        #expect(MenuBarTaskBadge.Tone.overdue.rgb == [0xFF, 0x3B, 0x30])
    }

    /// One digit, two digits and 99+ in buttons of several sizes: never cut off.
    @Test(arguments: [1, 12, 120], [18, 22, 24, 30, 38])
    func theBadgeStaysInTheButton(count: Int, width: Int) {
        for height in [18, 22, 24, 37] {
            let button = CGSize(width: width, height: height)
            let rect = MenuBarTaskBadge(count: count, tone: .today).rect(in: button, icon: icon)
            #expect(CGRect(origin: .zero, size: button).contains(rect), "\(button)")
            #expect(rect.height == 10 && rect.width >= rect.height)
        }
    }

    /// How much of the width and of the height of the icon the badge covers.
    private func covered(_ count: Int, in button: CGSize) -> CGSize {
        let box = CGRect(
            x: (button.width - icon.width) / 2, y: (button.height - icon.height) / 2, width: icon.width,
            height: icon.height)
        return MenuBarTaskBadge(count: count, tone: .today).rect(in: button, icon: icon).intersection(box).size
    }

    /// The item is wider while a badge is shown, so the badge stands over the edge of the icon and the motif stays
    /// readable (#1699).
    @Test func theBadgeStandsOverTheEdgeOfTheIcon() {
        let length = MenuBarTaskBadge.itemLength(icon: icon, thickness: 22)
        #expect(length == 30)
        #expect(MenuBarTaskBadge.itemLength(icon: icon, thickness: 37) == 37)
        let button = CGSize(width: length, height: 22)
        for (count, width) in [(1, 4), (12, 6.2), (120, 10.8)] {
            let size = covered(count, in: button)
            #expect(abs(size.width - width) < 0.001 && size.height == 8, "\(count) \(size)")
        }
    }

    /// Also in a button that is not wider the badge uses all the room: 2 pt at the right and above.
    @Test func aNarrowButtonIsUsedToItsEdge() {
        for count in [1, 12, 120] {
            let rect = MenuBarTaskBadge(count: count, tone: .today).rect(in: canvas, icon: icon)
            #expect(rect.maxX == canvas.width && rect.maxY == canvas.height)
        }
        #expect(covered(1, in: canvas) == CGSize(width: 8, height: 8))
    }

    /// With room at the right a wider number covers no more of the icon than one digit does.
    @Test func aWiderNumberGrowsToTheRightFirst() {
        for count in [1, 12, 120] {
            #expect(covered(count, in: CGSize(width: 44, height: 24)) == CGSize(width: 4, height: 8))
        }
    }

    /// Draws the badge into a bitmap (row 0 is the top) and reads the pixels, no window needed.
    private struct Bitmap {
        var rgba: [UInt8]
        var width: Int
        var height: Int
    }

    private func render(_ badge: MenuBarTaskBadge, scale: Int = 4) -> Bitmap {
        let width = Int(canvas.width) * scale
        let height = Int(canvas.height) * scale
        var data = [UInt8](repeating: 0, count: width * height * 4)
        data.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            badge.draw(in: context, canvas: canvas, icon: icon)
        }
        return Bitmap(rgba: data, width: width, height: height)
    }

    @Test func drawsOnlyTheBadgeInItsColor() {
        for tone in [MenuBarTaskBadge.Tone.today, .overdue] {
            let badge = MenuBarTaskBadge(count: 3, tone: tone)
            let image = render(badge)
            func pixel(_ x: Int, _ y: Int) -> [UInt8] {
                let i = (y * image.width + x) * 4
                return Array(image.rgba[i..<i + 4])
            }
            #expect(pixel(2, image.height - 2)[3] == 0)  // bottom left
            #expect(pixel(2, 2)[3] == 0)  // top left
            let rect = badge.rect(in: canvas, icon: icon)
            // The left part of the pill, away from the digit.
            let sample = pixel(Int((rect.minX + 1.2) * 4), image.height - Int(rect.midY * 4))
            #expect(sample[3] == 255)
            #expect(sample[0...2].map { Int($0) } == tone.rgb)
        }
    }

    @Test func theDigitIsWhite() {
        let image = render(MenuBarTaskBadge(count: 8, tone: .today))
        let pixels: [UInt8] = image.rgba
        var whiteCount = 0
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let isWhite: Bool = pixels[offset] > 240 && pixels[offset + 1] > 240 && pixels[offset + 2] > 240
            if isWhite && pixels[offset + 3] == 255 { whiteCount += 1 }
        }
        #expect(whiteCount > 10)
    }
}
