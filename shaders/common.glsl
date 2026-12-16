// Shared declarations for BAM upscale compute shaders (from TextureUp).
// Activations are stored as fp16 NHWC tensors with a 1 pixel zero border:
//   index(x, y, c) = ((y + 1) * (W + 2) + (x + 1)) * stride + c
// Buffers are addressed with buffer device addresses passed as push constants.
#extension GL_EXT_shader_explicit_arithmetic_types_float16 : require
#extension GL_EXT_shader_explicit_arithmetic_types_int64 : require
#extension GL_EXT_shader_16bit_storage : require
#extension GL_EXT_buffer_reference : require
#extension GL_EXT_buffer_reference2 : require
#extension GL_EXT_scalar_block_layout : require

layout(buffer_reference, scalar, buffer_reference_align = 2) buffer F16Buf { float16_t d[]; };
layout(buffer_reference, scalar, buffer_reference_align = 4) buffer F32Buf { float d[]; };
