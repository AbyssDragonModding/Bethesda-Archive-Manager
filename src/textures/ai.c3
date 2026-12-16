<*
 The AI upscale settings of the texture processing (TextureSettings.ai), and
 how each kind of texture goes through the networks (from TextureUp's
 families): pictures through the AI as RGB, normal maps too and then
 renormalised, one-channel data maps and packed masks one channel at a
 time so the channels don't bleed into each other, flow maps with Lanczos
 only (the networks would bend their vectors). The work is in bam::upscale.
*>
module bam::textures;

enum AiModel : char
{
	FAST,      // realesr-general-x4v3 (SRVGGNetCompact)
	QUALITY,   // RealESRGAN_x4plus (RRDBNet)
}

fn String AiModel.label(self)
{
	switch (self)
	{
		case FAST: return "Fast";
		case QUALITY: return "Quality";
	}
}

enum AiAlpha : char
{
	AI,        // alpha through the network too, as a grey picture
	LANCZOS,   // alpha resized with Lanczos 3 (faster)
}

struct AiUpscale
{
	bool on;
	AiModel model;
	char scale;     // 2 or 4 (0: 2)
	AiAlpha alpha;
}

fn uint AiUpscale.factor(&self) => self.scale == 4 ? 4 : 2;

<* How a kind of texture is upscaled. *>
enum AiMethod : char
{
	RGB,        // the colours through the network
	CHANNELS,   // each colour channel through the network on its own (one pass when grey)
	LANCZOS,    // no AI
}

fn AiMethod ai_method(TexTag type)
{
	switch (type)
	{
		case METALLIC:
		case ROUGHNESS:
		case AMBIENT_OCCLUSION:
		case HEIGHT:
		case GLOSSINESS:
		case OPACITY:
		case ENVIRONMENT_MASK:
			return CHANNELS;
		case FLOW:
			return LANCZOS;
		default:
			return RGB;
	}
}
