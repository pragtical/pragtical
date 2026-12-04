#version 450

layout(set = 2, binding = 0) uniform sampler2D canvas_sampler;
layout(set = 3, binding = 0) uniform ScaleUniforms {
  ivec4 size;
  ivec4 coordinates;
  ivec4 options;
} u;

layout(location = 0) in vec2 in_uv;
layout(location = 0) out vec4 out_color;

uvec4 pixel(ivec2 position) {
  return uvec4(texelFetch(canvas_sampler, position, 0) * 255.0 + 0.5);
}

void main() {
  ivec2 destination = ivec2(in_uv * vec2(u.size.zw));
  ivec2 fixed_position = u.coordinates.zw + destination * u.coordinates.xy;
  ivec2 position = fixed_position >> 16;
  if (u.options.x == 0) {
    out_color = vec4(pixel(position)) / 255.0;
    return;
  }

  // Match SDL's 16-bit positions, 7-bit weights, edge clamping and truncation.
  uvec2 fraction = uvec2((fixed_position >> 9) & 127);
  if (position.x < 0 || position.x >= u.size.x - 1) fraction.x = 0;
  if (position.y < 0 || position.y >= u.size.y - 1) fraction.y = 0;
  position = clamp(position, ivec2(0), u.size.xy - 1);
  ivec2 next_position = min(position + 1, u.size.xy - 1);
  uvec4 left = pixel(position) * (128 - fraction.y)
    + pixel(ivec2(position.x, next_position.y)) * fraction.y;
  uvec4 right = pixel(ivec2(next_position.x, position.y)) * (128 - fraction.y)
    + pixel(next_position) * fraction.y;
  if (u.options.y != 0) {
    // SDL's scalar fallback truncates the vertical interpolation first.
    left = (left >> 7) << 7;
    right = (right >> 7) << 7;
  }
  uvec4 result = (left * (128 - fraction.x) + right * fraction.x) >> 14;
  out_color = vec4(result) / 255.0;
}
