import CoreGraphics
import RealityKit
import SwiftUI
import UIKit

/// Soft studio lighting for the board on a phone. visionOS lights the board from the room around it; a phone has no
/// room light, so the board gets a generated studio environment as image-based light. That fill is what the chess
/// set's baked ambient-occlusion maps darken, so pieces read as solid shapes, with soft contact shading, and the
/// directional lights can stay gentle.
@MainActor
enum PhoneLighting {
    /// How bright the environment light is, as a power of two.
    static let intensityExponent: Float = 0.7

    /// Adds the environment light to `content` and has every model in the scene receive it, including pieces added
    /// later. Returns the subscription that keeps new entities lit.
    static func install(in content: inout RealityViewCameraContent, root: Entity) -> EventSubscription? {
        guard let image = studioPanorama(), let environment = try? EnvironmentResource(equirectangular: image, withName: "PhoneStudio") else {
            return nil
        }
        let light = Entity()
        light.name = "PhoneStudioLight"
        light.components.set(ImageBasedLightComponent(source: .single(environment), intensityExponent: intensityExponent))
        content.add(light)
        receive(light, on: root)
        return content.subscribe(to: SceneEvents.DidAddEntity.self, on: nil) { event in
            receive(light, on: event.entity)
        }
    }

    /// Sets the light as the image-based light of `entity` and everything under it.
    private static func receive(_ light: Entity, on entity: Entity) {
        guard entity !== light else { return }
        if entity.components.has(ModelComponent.self) {
            entity.components.set(ImageBasedLightReceiverComponent(imageBasedLight: light))
        }
        for child in entity.children { receive(light, on: child) }
    }

    /// A small equirectangular studio: a broad warm softbox overhead fading to dim walls at the horizon, and a dark
    /// warm floor, so light comes mostly from above, like a lamp over a table.
    private static func studioPanorama(width: Int = 256, height: Int = 128) -> CGImage? {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            // Elevation from +90 degrees at the top row to -90 at the bottom.
            let elevation = (0.5 - (Double(y) + 0.5) / Double(height)) * .pi
            let up = sin(elevation)
            let brightness: Double
            if up >= 0 {
                // Smoothly brighter toward the zenith, with a floor of soft wall light.
                let t = min(1, max(0, (up - 0.15) / 0.85))
                brightness = 0.32 + 0.68 * t * t * (3 - 2 * t)
            } else {
                brightness = 0.32 - 0.2 * min(1, -up * 3)
            }
            for x in 0..<width {
                // A slightly brighter side toward the player's left, where the key light comes from.
                let azimuth = Double(x) / Double(width) * 2 * .pi
                let side = 1 + 0.12 * cos(azimuth - .pi * 0.75) * max(0, up)
                let value = min(1, brightness * side)
                let index = (y * width + x) * 4
                pixels[index] = UInt8(min(255, value * 255))
                pixels[index + 1] = UInt8(min(255, value * 0.95 * 255))
                pixels[index + 2] = UInt8(min(255, value * 0.86 * 255))
                pixels[index + 3] = 255
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
