import RealityKit
import SwiftUI

/// The 3D version of CORTANA's avatar, built procedurally from primitives (no external assets).
/// Falls back to the 2D mascot when Reduce Motion is on.
struct Mascot3DView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if reduceMotion {
            MascotView(mood: .happy, animated: false)
        } else {
            RealityView { content in
                let mascot = MascotFactory.make()
                content.add(mascot)

                let camera = PerspectiveCamera()
                camera.camera.fieldOfViewInDegrees = 30
                camera.position = [0, 0.06, 1.05]
                camera.look(at: [0, 0.04, 0], from: camera.position, relativeTo: nil)
                content.add(camera)

                let key = DirectionalLight()
                key.light.intensity = 2800
                key.look(at: .zero, from: [0.6, 0.9, 1.0], relativeTo: nil)
                content.add(key)
                let fill = DirectionalLight()
                fill.light.intensity = 900
                fill.look(at: .zero, from: [-0.8, 0.2, 0.6], relativeTo: nil)
                content.add(fill)

                MascotFactory.animate(mascot)
            }
            .accessibilityHidden(true)
        }
    }
}

@MainActor
enum MascotFactory {
    static func pbr(_ hex: UInt32, roughness: Float = 0.35, clearcoat: Float = 0.8) -> PhysicallyBasedMaterial {
        var m = PhysicallyBasedMaterial()
        m.baseColor = .init(tint: NSColor(hex: hex))
        m.roughness = .init(floatLiteral: roughness)
        m.metallic = .init(floatLiteral: 0)
        m.clearcoat = .init(floatLiteral: clearcoat)
        m.clearcoatRoughness = 0.15
        return m
    }

    static func glow(_ hex: UInt32) -> UnlitMaterial { UnlitMaterial(color: NSColor(hex: hex)) }

    static func sphere(_ r: Float, _ material: any RealityKit.Material, at p: SIMD3<Float>, scale: SIMD3<Float> = [1, 1, 1]) -> ModelEntity {
        let e = ModelEntity(mesh: .generateSphere(radius: r), materials: [material])
        e.position = p
        e.scale = scale
        return e
    }

    static func make() -> Entity {
        let root = Entity()
        let body = Entity()
        root.addChild(body)

        // Body
        body.addChild(sphere(0.16, pbr(0x2F7BFF), at: [0, 0, 0]))
        // Feet
        body.addChild(sphere(0.05, pbr(0x1A56CC), at: [-0.07, -0.15, 0.03], scale: [1.2, 0.55, 1.1]))
        body.addChild(sphere(0.05, pbr(0x1A56CC), at: [0.07, -0.15, 0.03], scale: [1.2, 0.55, 1.1]))

        // Eyes
        for x: Float in [-0.055, 0.055] {
            body.addChild(sphere(0.042, pbr(0xFFFFFF, roughness: 0.2, clearcoat: 1), at: [x, 0.035, 0.128], scale: [1, 1.15, 0.6]))
            body.addChild(sphere(0.024, pbr(0x0F1E4A, roughness: 0.1, clearcoat: 1), at: [x, 0.03, 0.152], scale: [1, 1.1, 0.5]))
            body.addChild(sphere(0.007, glow(0xFFFFFF), at: [x - 0.008, 0.042, 0.163]))
            // Cheeks
            body.addChild(sphere(0.02, pbr(0xFF7A59, roughness: 0.6, clearcoat: 0), at: [x * 1.75, -0.03, 0.12], scale: [1.2, 0.8, 0.3]))
        }
        // Smile
        let smile = ModelEntity(mesh: .generateBox(size: [0.045, 0.012, 0.01], cornerRadius: 0.006), materials: [pbr(0x0F1E4A)])
        smile.position = [0, -0.03, 0.155]
        body.addChild(smile)

        // Dendrite antennae with glowing synapse nodes
        let tips: [(SIMD3<Float>, UInt32, Float)] = [([-0.11, 0.25, 0], 0x19C9A8, 0.45), ([0, 0.28, 0], 0xFFC23D, 0), ([0.11, 0.25, 0], 0xFF7A59, -0.45)]
        for (tip, color, tilt) in tips {
            let stalk = ModelEntity(mesh: .generateCylinder(height: 0.13, radius: 0.009), materials: [pbr(0x1A56CC)])
            stalk.position = [tip.x * 0.55, 0.19, 0]
            stalk.orientation = simd_quatf(angle: tilt, axis: [0, 0, 1])
            body.addChild(stalk)
            body.addChild(sphere(0.028, glow(color), at: tip))
            body.addChild(sphere(0.04, glow(color).withOpacity(0.25), at: tip))
        }
        root.position = [0, -0.02, 0]
        return root
    }

    /// Gentle idle: slow sway and bob, looping forever.
    static func animate(_ root: Entity) {
        guard let body = root.children.first else { return }
        var from = body.transform
        from.rotation = simd_quatf(angle: -0.25, axis: [0, 1, 0])
        var to = from
        to.rotation = simd_quatf(angle: 0.25, axis: [0, 1, 0])
        to.translation.y += 0.015
        let sway = FromToByAnimation(from: from, to: to, duration: 2.4, timing: .easeInOut,
                                     bindTarget: .transform, repeatMode: .autoReverse)
        if let resource = try? AnimationResource.generate(with: sway) {
            body.playAnimation(resource)
        }
    }
}

private extension UnlitMaterial {
    func withOpacity(_ value: Float) -> UnlitMaterial {
        var m = self
        m.blending = .transparent(opacity: .init(floatLiteral: value))
        return m
    }
}
