/// The Metal source of `RoomRenderer`, compiled when the 3D view first opens.
enum RoomShader {
    static let source = """
        #include <metal_stdlib>
        using namespace metal;

        // Layout matches SceneGeometry.Vertex: position with the pick number in w, normal, colour.
        struct SceneVertex {
            float4 position;
            float4 normal;
            float4 colour;
        };

        // Layout matches RoomUniforms in RoomRenderer.swift.
        struct RoomUniforms {
            float4x4 viewProjection;
            // xyz: the camera; w: the pick number to highlight, or -1.
            float4 eye;
            // xyz: the room's size; w: how strongly a metre of wave glows.
            float4 room;
            // xyz: a cell's size; w: how brightly the wave is drawn, 0 when there is none.
            float4 cell;
            // x: how far from one frame to the next; y: depth bias for lines, in clip units;
            // z: the room's own light, from 0, dimmed for a wave, to 1.
            float4 options;
        };

        struct Fragment {
            float4 position [[position, invariant]];
            float3 world;
            float3 normal;
            float4 colour;
            float pick;
        };

        static Fragment transform(SceneVertex v, constant RoomUniforms &u) {
            Fragment out;
            out.position = u.viewProjection * float4(v.position.xyz, 1);
            out.world = v.position.xyz;
            out.normal = v.normal.xyz;
            out.colour = v.colour;
            out.pick = v.position.w;
            return out;
        }

        vertex Fragment waveVertex(
            uint id [[vertex_id]], const device SceneVertex *vertices [[buffer(0)]],
            constant RoomUniforms &u [[buffer(1)]])
        {
            return transform(vertices[id], u);
        }

        vertex Fragment waveLineVertex(
            uint id [[vertex_id]], const device SceneVertex *vertices [[buffer(0)]],
            constant RoomUniforms &u [[buffer(1)]])
        {
            Fragment out = transform(vertices[id], u);
            out.position.z -= u.options.y * out.position.w;
            return out;
        }

        constexpr sampler air(filter::linear, address::clamp_to_edge);

        // The pressure at a point, from -1 to 1, between the two frames in the texture.
        static float pressure(texture3d<float> wave, float3 point, constant RoomUniforms &u) {
            float2 frames = wave.sample(air, point / u.room.xyz, level(0)).rg;
            return mix(frames.x, frames.y, u.options.x) * u.cell.w;
        }

        // The glow of the air between the camera and a point, and in w how much of what lies behind shows.
        // The room is closed, so every ray through its air ends on a surface that faces the camera.
        static float4 throughAir(
            texture3d<float> wave, float3 end, float2 pixel, constant RoomUniforms &u)
        {
            float3 eye = u.eye.xyz;
            float far = length(end - eye);
            float3 direction = (end - eye) / far;
            // An exact zero would divide to infinity times zero on the box's planes.
            float3 safe = select(direction, float3(1e-6), abs(direction) < 1e-6);
            float3 a = -eye / safe;
            float3 b = (u.room.xyz - eye) / safe;
            float3 low = min(a, b);
            float3 high = max(a, b);
            float start = max(max(low.x, low.y), max(low.z, 0.0));
            float stop = min(min(high.x, high.y), min(high.z, far));
            if (u.cell.w <= 0 || start >= stop) { return float4(0, 0, 0, 1); }
            const int steps = 72;
            float stride = (stop - start) / steps;
            // Interleaved gradient noise hides the steps.
            float offset = fract(52.9829189 * fract(dot(pixel, float2(0.06711056, 0.00583715))));
            float3 glow = 0;
            float clear = 1;
            for (int i = 0; i < steps; i++) {
                float p = pressure(wave, eye + direction * (start + (i + offset) * stride), u);
                float crest = smoothstep(0.22, 0.95, p);
                float trough = smoothstep(0.30, 0.95, -p);
                float amount = (crest * 0.40 + trough * 0.03) * u.room.w * stride;
                glow += clear * amount * (crest > trough ? float3(0.74, 0.92, 1.0) : float3(0.30, 0.38, 0.95));
                clear *= 1 - min(amount * 0.75, 1.0);
            }
            return float4(glow, clear);
        }

        // Surfaces lit from the eye, and dimmed while a wave is shown, with the pressure on them shown as
        // light where it is high and deep blue where it is low.
        static float3 surface(Fragment in, texture3d<float> wave, constant RoomUniforms &u) {
            float3 normal = normalize(in.normal);
            float facing = abs(dot(normal, normalize(u.eye.xyz - in.world)));
            float3 colour = in.colour.rgb * mix(0.20 + 0.28 * facing, 0.42 + 0.46 * facing, u.options.z);
            float light = dot(colour, float3(0.3, 0.5, 0.2));
            // A cell in from the surface, clear of the cells outside it.
            float p = pressure(wave, in.world + normal * u.cell.xyz, u);
            float high = max(p, 0.0);
            float low = max(-p, 0.0);
            colour = mix(
                colour, float3(0.70, 0.90, 1.0) * (0.30 + 0.95 * light), smoothstep(0.12, 0.95, high) * 0.70);
            colour = mix(
                colour, float3(0.10, 0.13, 0.36) * (0.3 + 1.3 * light), min(pow(low, 1.4) * 0.8, 0.6));
            if (u.eye.w >= 0 && abs(in.pick - u.eye.w) < 0.5) {
                colour = mix(colour, float3(1, 0.75, 0.2), 0.35);
            }
            return colour;
        }

        fragment float4 waveSurfaceFragment(
            Fragment in [[stage_in]], constant RoomUniforms &u [[buffer(1)]],
            texture3d<float> wave [[texture(0)]])
        {
            float4 glow = throughAir(wave, in.world, in.position.xy, u);
            // Points, which are not surfaces of the room, keep their own colour so they stand out.
            bool point = (in.pick >= 9999.5 && in.pick < 19999.5) || in.pick >= 39999.5;
            float3 colour = point ? in.colour.rgb : surface(in, wave, u);
            return float4(colour * glow.w + glow.rgb, 1);
        }

        // Openings and zones. An open face of the room has nothing behind it, so it carries the glow of
        // the air in front of it; the others lie before a surface that already does. Premultiplied.
        fragment float4 waveTranslucentFragment(
            Fragment in [[stage_in]], constant RoomUniforms &u [[buffer(1)]],
            texture3d<float> wave [[texture(0)]])
        {
            float alpha = in.colour.a * 0.5;
            float3 colour = in.colour.rgb * alpha;
            if (u.eye.w >= 0 && abs(in.pick - u.eye.w) < 0.5) { colour += float3(1, 0.75, 0.2) * 0.15; }
            if (in.pick >= 0) { return float4(colour, alpha); }
            float4 glow = throughAir(wave, in.world, in.position.xy, u);
            return float4(colour * glow.w + glow.rgb, 1 - (1 - alpha) * glow.w);
        }

        // The scene's lines are meant for a light ground; here they are pale on a dark one.
        fragment float4 waveLineFragment(Fragment in [[stage_in]]) {
            float3 colour = mix(in.colour.rgb, float3(0.80, 0.84, 0.90), 0.6);
            float alpha = in.colour.a * 0.45;
            return float4(colour * alpha, alpha);
        }
        """
}
