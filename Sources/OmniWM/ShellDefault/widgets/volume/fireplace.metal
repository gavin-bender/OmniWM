// SPDX-License-Identifier: GPL-2.0-only

float hearthFlame(float2 point, float time, float center, float width, float height, float phase) {
    float y = point.y / height;
    float sway = (sin(time * 2.6 + y * 5.0 + phase) * 0.11
        + sin(time * 1.4 - y * 8.0 + phase) * 0.055) * smoothstep(0.0, 1.0, y);
    float x = (point.x - center - sway) / width;
    float body = 1.0 - length(float2(x * (0.9 + max(y, 0.0) * 1.6), y * 1.22));
    float eddy = omni_noise(float2(point.x * 9.0 + phase, point.y * 9.0 - time * 3.0));
    return (body + (eddy - 0.5) * 0.42) * smoothstep(-0.055, 0.04, point.y);
}

float3 hearthLog(float3 behind, float2 point, float2 center, float angle, float radius, float flicker) {
    float2 axis = float2(cos(angle), sin(angle));
    float2 offset = point - center;
    float2 p = float2(dot(offset, axis), dot(offset, float2(-axis.y, axis.x)));
    float2 closest = float2(clamp(p.x, -0.37, 0.37), 0.0);
    float distance = length(p - closest);
    float shape = 1.0 - smoothstep(radius - 0.006, radius + 0.006, distance);
    float bark = omni_noise(float2(p.x * 13.0, p.y * 116.0));
    float surface = saturate(0.52 + p.y / radius * 0.4);
    float3 wood = mix(float3(0.043, 0.018, 0.014), float3(0.27, 0.095, 0.038), bark * surface);
    float charred = smoothstep(0.45, 0.85, bark) * exp(-p.x * p.x * 5.0);
    wood += float3(0.43, 0.078, 0.008) * charred * surface * flicker;
    return mix(behind, wood, shape);
}

float4 shade(float2 uv, constant OmniShader& shader) {
    float time = shader.time;
    float aspect = shader.size.x / max(shader.size.y, 1.0);
    float2 p = float2((uv.x - 0.5) * aspect, 0.77 - uv.y);
    float flicker = 0.86 + 0.1 * sin(time * 3.6) + 0.04 * cos(time * 7.3);

    // Staggered brick courses and the light they pick up from the fire.
    float row = floor(uv.y * 6.0);
    float2 brick = float2(uv.x * 5.0 + fract(row * 0.5), uv.y * 6.0);
    float2 joint = min(fract(brick), 1.0 - fract(brick));
    float mortar = 1.0 - smoothstep(0.012, 0.036, min(joint.x, joint.y));
    float grain = omni_noise(p * 76.0) * 0.35 + omni_noise(floor(brick) * 0.83) * 0.65;
    float glow = exp(-dot(p * float2(1.55, 2.22), p * float2(1.55, 2.22))) * flicker;
    float3 color = float3(0.037, 0.024, 0.022) + float3(0.34, 0.12, 0.054) * glow * (0.55 + grain * 0.55);
    color *= 1.0 - mortar * 0.35 * (1.0 - smoothstep(0.76, 0.80, uv.y));
    color *= 1.0 - smoothstep(0.78, 0.83, uv.y) * 0.5;

    float flame = hearthFlame(p, time, -0.23, 0.24, 0.57 + 0.07 * sin(time * 2.1), 1.8);
    flame = max(flame, hearthFlame(p, time, 0.02, 0.30, 0.77 + 0.08 * sin(time * 1.8), 0.5));
    flame = max(flame, hearthFlame(p, time, 0.24, 0.22, 0.50 + 0.08 * cos(time * 2.4), 3.2));
    float3 fire = mix(float3(0.91, 0.16, 0.021), float3(1.0, 0.57, 0.08), smoothstep(0.08, 0.50, flame));
    fire = mix(fire, float3(1.0, 0.91, 0.55), smoothstep(0.42, 0.85, flame));
    color = mix(color, fire, smoothstep(0.013, 0.18, flame));

    color = hearthLog(color, p, float2(-0.03, -0.045), 0.19, 0.067, flicker);
    color = hearthLog(color, p, float2(0.07, -0.092), -0.14, 0.073, flicker);

    // Each ember follows its own rise, drift and fade cycle.
    for (int i = 0; i < 12; ++i) {
        float seed = float(i) + 1.0;
        float age = fract(time * (0.31 + 0.12 * fract(seed * 0.618)) + seed * 0.381);
        float2 origin = float2(
            (fract(seed * 0.618) - 0.5) * 0.68 + sin(age * 5.0 + seed) * age * 0.15,
            0.02 + age * (0.47 + fract(seed * 0.732) * 0.32));
        float spark = 1.0 - smoothstep(0.002, 0.008, distance(p, origin));
        float life = smoothstep(0.0, 0.13, age) * (1.0 - smoothstep(0.48, 1.0, age));
        color += float3(0.93, 0.38, 0.085) * spark * life;
    }

    return float4(saturate(color), 1.0);
}
