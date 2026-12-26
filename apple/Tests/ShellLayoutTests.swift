import CoreGraphics
import Testing
@testable import TapsCore

struct ShellLayoutTests {
    @Test func resolvesEveryDeviceShape() {
        #expect(ShellLayout.resolve(device: .phone, size: CGSize(width: 874, height: 402)) == .phone)
        #expect(ShellLayout.resolve(device: .phone, size: CGSize(width: 844, height: 390)) == .phone)
        #expect(ShellLayout.resolve(device: .pad, size: CGSize(width: 820, height: 1180)) == .phone)
        #expect(ShellLayout.resolve(device: .pad, size: CGSize(width: 1180, height: 820)) == .wide)
        #expect(ShellLayout.resolve(device: .pad, size: CGSize(width: 880, height: 700)) == .phone)
        #expect(ShellLayout.resolve(device: .pad, size: CGSize(width: 900, height: 900)) == .phone)
        #expect(ShellLayout.resolve(device: .pad, size: CGSize(width: 1366, height: 1024)) == .wide)
        #expect(ShellLayout.resolve(device: .mac, size: CGSize(width: 720, height: 520)) == .wide)
    }
}
