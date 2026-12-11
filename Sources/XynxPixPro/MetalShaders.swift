// Metal Shading Language multi-pass portrait retouching pipeline.
//
// Pass graph (P1-6 multi-pass architecture + P0-5 LayerBlend + P3 studio parity):
//   1. vs_mesh / fs_mesh       — grid-mesh warp of source and masks (alpha preserved)
//   2. fs_median / fs_blur     — quarter-res 3x3 median, narrow & wide separable gaussian
//   3. fs_pass_spotless        — directional Spotless + isotropy guard + Grease + SkinDB
//   4. fs_pass_retouch         — RetouchHLFreq + RetouchFoggy + redness + wrinkles + NeckLineV3
//   5. fs_pass_blend           — LayerBlend 5 modes: makeup, FaceStereo, EyeWhiten, IrisEditing,
//                                teeth whitening & gap refine, hair gloss/seam, glasses, body skin, clothes
//   6. fs_pass_final           — disc-kernel LensBlur bokeh, background, studio light, Glow bloom,
//                                colour grading, vignette, RealGrain, before/after split
//
// License boundary: formula/constant reimplementation only.

import Foundation

enum MetalShaders {
    /// GLSL-style float literal (always has a decimal point).
    private static func f(_ v: Double) -> String {
        if v == v.rounded() && abs(v) < 1e15 {
            return String(format: "%.1f", v)
        }
        return String(v)
    }

    /// Complete MSL source for the multi-pass pipeline, with constants substituted.
    static func source(_ k: Retouch.EvotoConsts = Retouch.evotoConsts) -> String {
        """
        #include <metal_stdlib>
        using namespace metal;

        constexpr sampler SMP(address::clamp_to_edge, filter::linear);
        constexpr sampler SMP_NEAREST(address::clamp_to_edge, filter::nearest);
        constexpr sampler SMP_REPEAT(address::repeat, filter::linear);

        constant float LUMA_R = 0.2126;
        constant float LUMA_G = 0.7152;
        constant float LUMA_B = 0.0722;
        constant float3 LUMA = float3(LUMA_R, LUMA_G, LUMA_B);

        // Retouch constants (XynxPix choices shared with Retouch.EvotoConsts).
        constant float SPOT_DIST_FACTOR = \(f(k.spotDistFactor));
        constant float SPOT_DIST_THRESHOLD = \(f(k.spotDistThreshold));
        constant float SPOT_DARK_DIFF_MIN = \(f(k.spotDarkDiffMin));
        constant float SPOT_DARK_DIFF_MAX = \(f(k.spotDarkDiffMax));
        constant float SPOT_WHITE_DIFF_FACTOR = \(f(k.spotWhiteDiffFactor));
        constant float HL_ACNE_THRESHOLD = \(f(k.hlAcneThreshold));
        constant float HL_SPOT_HF_FACTOR = \(f(k.hlSpotHighFreqFactor));
        constant float HL_SPOT_LF_ALPHA = \(f(k.hlSpotLowFreqAlpha));
        constant float HL_DIFF_MIN = \(f(k.hlDiffMin));
        constant float HL_DIFF_MAX = \(f(k.hlDiffMax));
        constant float GRAIN_THRESHOLD = \(f(k.grainThreshold));
        constant float3 GRAIN_STRENGTH = float3(\(f(k.grainStrengthY)), \(f(k.grainStrengthC)), \(f(k.grainStrengthC)));
        constant float FOGGY_BLUR_PAD = \(f(k.foggyBlurPadding));
        constant float FOGGY_PAD_VAL = \(f(k.foggyPaddingVal));
        constant float FOGGY_EXPAND = \(f(k.foggyExpandFactor));
        constant float FOGGY_VAR_PAD = \(f(k.foggyVarPadding));
        constant float FOGGY_MIX_ALPHA = \(f(k.foggyWeightMixAlpha));
        constant float FOGGY_SHARP_FAC = \(f(k.foggySharpFactor));
        constant float FOGGY_SHARP_MIN = \(f(k.foggySharpMin));
        constant float FOGGY_SHARP_MAX = \(f(k.foggySharpMax));
        constant float FOGGY_SHARP_ALPHA = \(f(k.foggySharpAlpha));

        struct VOut { float4 pos [[position]]; float2 uv; };

        // ---- uniform blocks (flat float layout, matched by MetalRenderer.swift) ----
        struct CompU {
            float texelx, texely, sizex, sizey, split, showOrig, seed;
            float exposure, contrast, highlights, shadows, temp, tint, sat, clarity, vignette, grain;
            float bgBlur, bgDim, bgClean, studioLight, studioDir, clothesSmooth;
            float glow, lensBlur, bodySkinSmooth, hairGlossGlobal, studioBlendMode;
            float whites, blacks, dehaze, vibrance, textureAmt;
            float clothesLint, clothesMoire;
            float bgReplaceMode, bgColorR, bgColorG, bgColorB, bgColor2R, bgColor2G, bgColor2B, bgEdgeFeather;
            float hairSmooth, grayHairRemove, handVeins;
        };

        // 10 vec4 blocks × 32 faces = 1280 floats (5120 bytes in MTLBuffer)
        struct Faces {
            float4 a[32]; // skinSmooth, skinTexture, skinTone, redness
            float4 b[32]; // darkCircles, eyeBrighten, eyeClarity, teethWhite
            float4 c[32]; // blemishRemove, nasolabial, eyeWrinkles, neckWrinkles
            float4 d[32]; // doubleChin, foggySmooth, skinDB, greaseRemove
            float4 e[32]; // lipColor, lipMakeup, blush, blushTone
            float4 f[32]; // eyeMakeup, lashLine, strayHair, glassesGlare
            float4 g[32]; // faceStereo, eyeWhiten, irisEnhance, teethRefine
            float4 h[32]; // hairGloss, hairSeam, neckRefine, makeupBlendMode
            float4 i[32]; // foreheadWrinkles, eyeBags, lipWrinkles, protectBeard
            float4 j[32]; // redEyeRemove, eyebrowEnhance, skinTemp(-1..1), skinGlow
        };

        struct Pal { float4 lip[6]; float4 blush[4]; };
        struct HSL { float4 band[8]; }; // Red, Orange, Yellow, Green, Aqua, Blue, Purple, Magenta (H,S,L,0)

        inline float3 rgb2hsl(float3 c) {
            float mx = max(c.r, max(c.g, c.b));
            float mn = min(c.r, min(c.g, c.b));
            float l = 0.5 * (mx + mn);
            float d = mx - mn;
            if (d < 1e-5) return float3(0.0, 0.0, l);
            float s = d / (1.0 - abs(2.0 * l - 1.0) + 1e-5);
            float h;
            if (mx == c.r)      h = fmod((c.g - c.b) / d + 6.0, 6.0);
            else if (mx == c.g) h = (c.b - c.r) / d + 2.0;
            else                h = (c.r - c.g) / d + 4.0;
            return float3(h / 6.0, clamp(s, 0.0, 1.0), clamp(l, 0.0, 1.0));
        }

        inline float3 hsl2rgb(float3 hsl) {
            float h = fract(hsl.x) * 6.0;
            float s = clamp(hsl.y, 0.0, 1.0);
            float l = clamp(hsl.z, 0.0, 1.0);
            float c = (1.0 - abs(2.0 * l - 1.0)) * s;
            float x = c * (1.0 - abs(fmod(h, 2.0) - 1.0));
            float3 rgb;
            if      (h < 1.0) rgb = float3(c, x, 0.0);
            else if (h < 2.0) rgb = float3(x, c, 0.0);
            else if (h < 3.0) rgb = float3(0.0, c, x);
            else if (h < 4.0) rgb = float3(0.0, x, c);
            else if (h < 5.0) rgb = float3(x, 0.0, c);
            else              rgb = float3(c, 0.0, x);
            return clamp(rgb + (l - 0.5 * c), 0.0, 1.0);
        }

        inline float lumaOf(float3 c) { return dot(c, LUMA); }

        inline float3 tinted(float3 tint, float l) {
            float tl = max(lumaOf(tint), 0.06);
            return tint * (max(l, 0.015) / tl);
        }

        // ---- LayerBlend 5 modes: 0=Normal, 1=Multiply, 2=Screen, 3=Darken, 4=Lighten ----
        inline float3 blendNormal(float3 base, float3 top)   { return top; }
        inline float3 blendMultiply(float3 base, float3 top) { return base * top; }
        inline float3 blendScreen(float3 base, float3 top)   { return 1.0 - (1.0 - base) * (1.0 - top); }
        inline float3 blendDarken(float3 base, float3 top)   { return min(base, top); }
        inline float3 blendLighten(float3 base, float3 top)  { return max(base, top); }

        inline float3 applyLayerBlend(int mode, float3 base, float3 top, float alpha) {
            float a = clamp(alpha, 0.0, 1.0);
            if (a <= 0.0001) return base;
            float3 b;
            if (mode == 1)      b = blendMultiply(base, top);
            else if (mode == 2) b = blendScreen(base, top);
            else if (mode == 3) b = blendDarken(base, top);
            else if (mode == 4) b = blendLighten(base, top);
            else                b = blendNormal(base, top);
            return clamp(mix(base, b, a), 0.0, 1.0);
        }

        inline int faceIndexFromCode(float code, thread float& hasFace) {
            hasFace = step(0.013, code);
            return int(clamp(code * (255.0 / 7.0) + 0.5, 1.0, 32.0)) - 1;
        }

        // ======================= vertex =======================
        vertex VOut vs_fullscreen(uint vid [[vertex_id]], device const float2* quad [[buffer(0)]]) {
            float2 p = quad[vid];
            VOut o;
            o.pos = float4(p, 0.0, 1.0);
            float2 uv = p * 0.5 + 0.5;
            uv.y = 1.0 - uv.y;
            o.uv = uv;
            return o;
        }

        vertex VOut vs_mesh(uint vid [[vertex_id]],
                            device const float2* positions [[buffer(0)]],
                            device const float2* uvs [[buffer(1)]]) {
            VOut o;
            float2 p = positions[vid];
            o.pos = float4(p.x, -p.y, 0.0, 1.0);
            o.uv = uvs[vid];
            return o;
        }

        // ======================= Pass 1: mesh warp (preserves RGBA) =======================
        fragment float4 fs_mesh(VOut in [[stage_in]], texture2d<float> uTex [[texture(0)]]) {
            return uTex.sample(SMP, in.uv);
        }

        // ======================= Pass 2a: separable gaussian =======================
        fragment float4 fs_blur(VOut in [[stage_in]],
                                texture2d<float> uTex [[texture(0)]],
                                constant float2& uStep [[buffer(0)]]) {
            float2 uv = in.uv;
            float3 c = uTex.sample(SMP, uv).rgb * 0.2270;
            c += (uTex.sample(SMP, uv + uStep * 1.0).rgb + uTex.sample(SMP, uv - uStep * 1.0).rgb) * 0.1945;
            c += (uTex.sample(SMP, uv + uStep * 2.0).rgb + uTex.sample(SMP, uv - uStep * 2.0).rgb) * 0.1216;
            c += (uTex.sample(SMP, uv + uStep * 3.0).rgb + uTex.sample(SMP, uv - uStep * 3.0).rgb) * 0.0540;
            c += (uTex.sample(SMP, uv + uStep * 4.0).rgb + uTex.sample(SMP, uv - uStep * 4.0).rgb) * 0.0162;
            return float4(c, 1.0);
        }

        // ======================= Pass 2b: 3x3 median =======================
        inline void s2(thread float3& a, thread float3& b){ float3 t = a; a = min(a, b); b = max(t, b); }
        inline void mn3(thread float3& a, thread float3& b, thread float3& c){ s2(a, b); s2(a, c); }
        inline void mx3(thread float3& a, thread float3& b, thread float3& c){ s2(b, c); s2(a, c); }
        inline void mnmx3(thread float3& a, thread float3& b, thread float3& c){ mx3(a, b, c); s2(a, b); }
        inline void mnmx4(thread float3& a, thread float3& b, thread float3& c, thread float3& d){
            s2(a, b); s2(c, d); s2(a, c); s2(b, d);
        }
        inline void mnmx5(thread float3& a, thread float3& b, thread float3& c, thread float3& d, thread float3& e){
            s2(a, b); s2(c, d); mn3(a, c, e); mx3(b, d, e);
        }
        inline void mnmx6(thread float3& a, thread float3& b, thread float3& c, thread float3& d, thread float3& e, thread float3& f){
            s2(a, d); s2(b, e); s2(c, f); mn3(a, b, c); mx3(d, e, f);
        }

        fragment float4 fs_median(VOut in [[stage_in]],
                                  texture2d<float> uTex [[texture(0)]],
                                  constant float2& uStep [[buffer(0)]]) {
            float2 uv = in.uv;
            float hor = uStep.x, ver = uStep.y;
            float3 v0 = uTex.sample(SMP, uv + float2(-hor, -ver)).rgb;
            float3 v1 = uTex.sample(SMP, uv + float2( 0.0, -ver)).rgb;
            float3 v2 = uTex.sample(SMP, uv + float2( hor, -ver)).rgb;
            float3 v3 = uTex.sample(SMP, uv + float2(-hor,  0.0)).rgb;
            float3 v4 = uTex.sample(SMP, uv).rgb;
            float3 v5 = uTex.sample(SMP, uv + float2( hor,  0.0)).rgb;
            mnmx6(v0, v1, v2, v3, v4, v5);
            v5 = uTex.sample(SMP, uv + float2(-hor, ver)).rgb;
            mnmx5(v1, v2, v3, v4, v5);
            v5 = uTex.sample(SMP, uv + float2( 0.0, ver)).rgb;
            mnmx4(v2, v3, v4, v5);
            v5 = uTex.sample(SMP, uv + float2( hor, ver)).rgb;
            mnmx3(v3, v4, v5);
            return float4(v4, 1.0);
        }

        // ======================= Catmull-Rom 9-tap bicubic =======================
        float4 sampleCatmullRom(texture2d<float> tex, float2 uv, float2 texSize) {
            float2 samplePos = uv * texSize;
            float2 texPos1 = floor(samplePos - 0.5) + 0.5;
            float2 fr = samplePos - texPos1;
            float2 w0 = fr * (-0.5 + fr * (1.0 - 0.5 * fr));
            float2 w1 = 1.0 + fr * fr * (-2.5 + 1.5 * fr);
            float2 w2 = fr * (0.5 + fr * (2.0 - 1.5 * fr));
            float2 w3 = fr * fr * (-0.5 + 0.5 * fr);
            float2 w12 = w1 + w2;
            float2 offset12 = w2 / w12;
            float2 p0 = (texPos1 - 1.0) / texSize;
            float2 p3 = (texPos1 + 2.0) / texSize;
            float2 p12 = (texPos1 + offset12) / texSize;
            float4 r = float4(0.0);
            r += tex.sample(SMP_REPEAT, float2(p0.x,  p0.y))  * w0.x  * w0.y;
            r += tex.sample(SMP_REPEAT, float2(p12.x, p0.y))  * w12.x * w0.y;
            r += tex.sample(SMP_REPEAT, float2(p3.x,  p0.y))  * w3.x  * w0.y;
            r += tex.sample(SMP_REPEAT, float2(p0.x,  p12.y)) * w0.x  * w12.y;
            r += tex.sample(SMP_REPEAT, float2(p12.x, p12.y)) * w12.x * w12.y;
            r += tex.sample(SMP_REPEAT, float2(p3.x,  p12.y)) * w3.x  * w12.y;
            r += tex.sample(SMP_REPEAT, float2(p0.x,  p3.y))  * w0.x  * w3.y;
            r += tex.sample(SMP_REPEAT, float2(p12.x, p3.y))  * w12.x * w3.y;
            r += tex.sample(SMP_REPEAT, float2(p3.x,  p3.y))  * w3.x  * w3.y;
            return r;
        }

        // ======================= Pass 3: Spotless + Grease + SkinDB =======================
        // Output alpha packs isoW so Pass 4 (HLFreq spotless) reuses the isotropy guard.
        fragment float4 fs_pass_spotless(VOut in [[stage_in]],
            texture2d<float> uWarp     [[texture(0)]],
            texture2d<float> uBlur     [[texture(1)]],
            texture2d<float> uBlurWide [[texture(2)]],
            texture2d<float> uMask     [[texture(3)]],
            texture2d<float> uFaceIdx  [[texture(4)]],
            texture2d<float> uDetail   [[texture(5)]],
            constant CompU& U          [[buffer(0)]],
            constant Faces& FP         [[buffer(1)]]) {

            float2 uv = in.uv;
            float2 uTexel = float2(U.texelx, U.texely);
            float2 uSize = float2(U.sizex, U.sizey);

            float3 c = uWarp.sample(SMP, uv).rgb;
            float3 lo = uBlur.sample(SMP, uv).rgb;
            float3 wide = uBlurWide.sample(SMP, uv).rgb;
            float skin = clamp(uMask.sample(SMP, uv).r, 0.0, 1.0);

            float hasFace = 0.0;
            int fi = faceIndexFromCode(uFaceIdx.sample(SMP_NEAREST, uv).r, hasFace);
            float4 Cp = FP.c[fi] * hasFace;
            float4 Dp = FP.d[fi] * hasFace;
            float4 Ip = FP.i[fi] * hasFace;

            float flat = 1.0 - smoothstep(0.035, 0.11, length(lo - wide));
            // Optional beard protection: preserve dark, high-texture facial hair follicles
            float beardGuard = 1.0;
            if (Ip.w > 0.5) {
                float darkHair = (1.0 - smoothstep(0.12, 0.36, lumaOf(c))) * smoothstep(0.025, 0.09, length(c - lo));
                beardGuard = 1.0 - darkHair * 0.92;
            }
            float skinR = skin * flat * beardGuard;
            float3 res = c;

            // 3a. Directional Spotless + 8-direction isotropy guard
            float spotF = clamp(hasFace * skinR * Cp.x, 0.0, 1.0);
            float isoW = 1.0;
            if (spotF > 0.0) {
                float r = max(3.0, 0.0045 * max(uSize.x, uSize.y));
                float lc = lumaOf(c);
                float dMin = 1e3, dMax = -1e3;
                for (int k = 0; k < 8; k++) {
                    float a = float(k) * 0.78539816;
                    float2 o = float2(cos(a), sin(a)) * r * uTexel;
                    float d = lumaOf(uWarp.sample(SMP, uv + o).rgb) - lc;
                    dMin = min(dMin, d); dMax = max(dMax, d);
                }
                float iso = max(dMin / max(dMax, 1e-3), (-dMax) / max(-dMin, 1e-3));
                isoW = smoothstep(0.12, 0.40, iso);
                spotF *= isoW;
            }
            if (spotF > 0.0) {
                float dPos = length(max(lo - c, 0.0)) * SPOT_DIST_FACTOR;
                if (dPos > SPOT_DIST_THRESHOLD) {
                    float3 dd = clamp(lo - c, SPOT_DARK_DIFF_MIN, SPOT_DARK_DIFF_MAX);
                    res = mix(c, min(c + dd, 1.0), spotF);
                } else {
                    float dNeg = length(max(c - lo, 0.0)) * SPOT_DIST_FACTOR;
                    if (dNeg > SPOT_DIST_THRESHOLD) {
                        res = mix(c, lo + (c - lo) * SPOT_WHITE_DIFF_FACTOR, spotF);
                    }
                }
            }

            // 3b. Grease (calibrated specular shine suppression on skin, boosted in T-zone uDetail.a)
            float greaseAmt = clamp(Dp.w, 0.0, 1.0) * skin;
            if (greaseAmt > 0.001) {
                float tzone = 0.78 + 0.32 * clamp(uDetail.sample(SMP, uv).a, 0.0, 1.0);
                float lum = lumaOf(res);
                float maxC = max(res.r, max(res.g, res.b));
                float minC = min(res.r, min(res.g, res.b));
                float sat = maxC > 1e-4 ? (maxC - minC) / maxC : 0.0;
                float spec = smoothstep(0.56, 0.88, lum) * (1.0 - smoothstep(0.06, 0.38, sat));
                float pull = clamp(spec * greaseAmt * tzone * 0.85, 0.0, 0.92);
                float3 diffuse = mix(wide, float3(lumaOf(wide)), 0.12);
                float3 matte = min(diffuse, res);
                res = applyLayerBlend(3, res, matte, pull); // Darken blend keeps natural pores
            }

            // 3c. SkinDB (Dodge & Burn low-frequency unevenness equalization)
            float dbAmt = clamp(Dp.z, 0.0, 1.0) * skinR;
            if (dbAmt > 0.001) {
                float3 blotch = wide - lo;
                float ld = lumaOf(blotch);
                float corr = clamp(ld * 0.65, -0.12, 0.12) * dbAmt;
                res = clamp(res + float3(corr, corr * 0.96, corr * 0.92), 0.0, 1.0);
            }

            return float4(clamp(res, 0.0, 1.0), isoW);
        }

        // ======================= Pass 4: Frequency Retouch + RetouchFoggy + Wrinkles =======================
        fragment float4 fs_pass_retouch(VOut in [[stage_in]],
            texture2d<float> uPrev     [[texture(0)]],
            texture2d<float> uBlur     [[texture(1)]],
            texture2d<float> uBlurWide [[texture(2)]],
            texture2d<float> uMedian   [[texture(3)]],
            texture2d<float> uMask     [[texture(4)]],
            texture2d<float> uUnder    [[texture(5)]],
            texture2d<float> uWrinkle  [[texture(6)]],
            texture2d<float> uFaceIdx  [[texture(7)]],
            texture2d<float> uMakeup   [[texture(8)]],
            texture2d<float> uStereo   [[texture(9)]],
            constant CompU& U          [[buffer(0)]],
            constant Faces& FP         [[buffer(1)]]) {

            float2 uv = in.uv;
            float2 uTexel = float2(U.texelx, U.texely);

            float4 prev = uPrev.sample(SMP, uv);
            float3 res = prev.rgb;
            float isoW = prev.a;

            float3 lo = uBlur.sample(SMP, uv).rgb;
            float3 wide = uBlurWide.sample(SMP, uv).rgb;
            float3 med = uMedian.sample(SMP, uv).rgb;
            float4 m = uMask.sample(SMP, uv);
            float4 mk = uMakeup.sample(SMP, uv);
            float4 st = uStereo.sample(SMP, uv);
            float skin = clamp(m.r, 0.0, 1.0);

            float hasFace = 0.0;
            int fi = faceIndexFromCode(uFaceIdx.sample(SMP_NEAREST, uv).r, hasFace);
            float4 A  = FP.a[fi] * hasFace;
            float4 Bp = FP.b[fi] * hasFace;
            float4 Cp = FP.c[fi] * hasFace;
            float4 Dp = FP.d[fi] * hasFace;
            float4 Hp = FP.h[fi] * hasFace;
            float4 Ip = FP.i[fi] * hasFace;
            float4 Jp = FP.j[fi] * hasFace;

            float flat = 1.0 - smoothstep(0.035, 0.11, length(lo - wide));
            float beardGuard = 1.0;
            if (Ip.w > 0.5) {
                float darkHair = (1.0 - smoothstep(0.12, 0.36, lumaOf(res))) * smoothstep(0.025, 0.09, length(res - lo));
                beardGuard = 1.0 - darkHair * 0.92;
            }
            float skinR = skin * flat * beardGuard;

            // 4a. High/low frequency skin retouch (RetouchHLFreqProcessSimple)
            if (skinR > 0.001) {
                float3 src = res;
                float3 base = med;
                float3 newBase = lo;
                float3 high = src - base;
                float3 resHigh = high;
                float3 ref = src;
                float spotDeg = Cp.x;
                if (spotDeg > 0.0) {
                    float refW = length(high) * 0.577350259;
                    float darkest = min(src.r, min(src.g, src.b));
                    if (refW > HL_ACNE_THRESHOLD || darkest < 0.01) {
                        resHigh = mix(high, high * HL_SPOT_HF_FACTOR, spotDeg * skinR * isoW);
                        float ma = min(HL_SPOT_LF_ALPHA + 0.2, 1.0);
                        ref = mix(base, newBase, ma * spotDeg * skinR * isoW) + resHigh;
                    }
                }
                float retDeg = A.x;
                if (retDeg > 0.0) {
                    float3 v = resHigh * 7.07;
                    v = min(v * v, float3(1.0));
                    float p = clamp((min(src.r, newBase.r - 0.1) - 0.2) * 4.0, 0.0, 1.0);
                    float meanVar = (v.r + v.g + v.b) / 3.0;
                    float wf = mix(1.0, 1.0 - meanVar / (meanVar + 0.1), 0.9);
                    float w = wf * p * retDeg;
                    // Exact frequency separation: blend toward smooth low-freq + scaled high-freq pores
                    // so small skinSmooth never over-sharpens pores.
                    float3 smoothTarget = newBase + resHigh * (clamp(A.y, 0.0, 1.0) * 0.72);
                    ref = mix(ref, smoothTarget, w);
                }
                float3 diff = clamp(ref - src, HL_DIFF_MIN, HL_DIFF_MAX);
                res = mix(src, src + diff, skinR);
            }

            // 4b. RetouchFoggy (variance-weighted velvety smooth + G-channel high-pass sharpening)
            float foggyDeg = clamp(Dp.y, 0.0, 1.0) * skinR;
            if (foggyDeg > 0.001) {
                float3 fDiff = res - lo;
                float3 fv = min((fDiff * 7.07) * (fDiff * 7.07), float3(1.0));
                float fMeanVar = (fv.r + fv.g + fv.b) / 3.0;
                float wVar = 1.0 - fMeanVar / (fMeanVar + FOGGY_VAR_PAD);
                float wColor = clamp((min(res.r, lo.r + FOGGY_BLUR_PAD) + FOGGY_PAD_VAL) * FOGGY_EXPAND, 0.0, 1.0);
                float fw = mix(1.0, wVar, FOGGY_MIX_ALPHA) * (0.25 + 0.75 * wColor) * foggyDeg;
                float3 fOut = mix(res, lo, fw);
                float sa = FOGGY_SHARP_ALPHA * foggyDeg;
                if (sa > 0.001) {
                    float hp = clamp(FOGGY_SHARP_FAC * (res.g - lo.g), FOGGY_SHARP_MIN, FOGGY_SHARP_MAX);
                    fOut = mix(fOut, clamp(fOut + float3(hp), 0.0, 1.0), sa);
                }
                res = fOut;
            }

            // Skin tone uniformity, skin-only temperature & porcelain skin glow
            res = mix(res, lo, A.z * 0.24 * skinR);
            if (abs(Jp.z) > 0.001 && skin > 0.001) {
                float sTemp = clamp(Jp.z, -1.0, 1.0) * skin;
                res.r += sTemp * 0.085;
                res.b -= sTemp * 0.085;
                res.g += sTemp * 0.015;
            }
            if (Jp.w > 0.001 && skin > 0.001) {
                float sg = clamp(Jp.w, 0.0, 1.0) * skin;
                float sl = lumaOf(res);
                float protect = 1.0 - smoothstep(0.75, 0.96, sl);
                float3 glowSkin = clamp(res * 1.12 + float3(0.04, 0.036, 0.032), 0.0, 1.0);
                res = applyLayerBlend(2, res, glowSkin, sg * 0.28 * protect);
            }

            // Redness reduction
            float red = max(0.0, res.r - 0.5 * (res.g + res.b));
            res.r -= red * (A.w * 0.85) * skin;
            res.g += red * (A.w * 0.10) * skin;

            // 4c. Wrinkles (nasolabial, eye wrinkles, and directional NeckLineV3 horizontal crease filter)
            float4 wr = uWrinkle.sample(SMP, uv);
            float wFaceAmt = clamp(wr.r * Cp.y + wr.g * Cp.z, 0.0, 1.0);
            if (wFaceAmt > 0.001) {
                float crease = smoothstep(0.0, 0.02, lumaOf(wide - res));
                res = mix(res, wide, crease * wFaceAmt * 0.85);
                res += crease * wFaceAmt * 0.015;
            }
            float neckAmt = clamp(wr.b * max(Cp.w, Hp.z), 0.0, 1.0);
            if (neckAmt > 0.001) {
                // NeckLineV3: isolate horizontal creases by comparing current pixel against
                // vertically offset samples above and below (stronger response to horizontal lines).
                float3 upC = uPrev.sample(SMP, uv + float2(0.0, -uTexel.y * 4.5)).rgb;
                float3 dnC = uPrev.sample(SMP, uv + float2(0.0,  uTexel.y * 4.5)).rgb;
                float3 vertRef = 0.5 * (upC + dnC);
                float hCrease = smoothstep(0.005, 0.032, lumaOf(vertRef - res));
                float3 neckTarget = mix(wide, vertRef, 0.65);
                res = mix(res, neckTarget, hCrease * neckAmt * 0.88);
                res += hCrease * neckAmt * 0.012;
            }

            // 4d. Under-eye (calibrated for both bright studio & dim photos), eye-bags, forehead & lip wrinkles
            float4 und = uUnder.sample(SMP, uv);
            float lum0 = lumaOf(res);
            float ue = clamp(und.r, 0.0, 1.0) * Bp.x;
            if (ue > 0.001) {
                float localDip = max(0.0, lumaOf(wide) - lum0);
                float shadowGate = 1.0 - smoothstep(0.15, 0.85, lum0);
                res = mix(res, max(res, wide), clamp(localDip * 6.0, 0.0, 0.75) * ue * 0.65);
                res += (shadowGate * 0.14 + localDip * 0.45) * ue;
                res.b -= ue * 0.022;
            }
            // Eye bags (lower trough below aegyo-sal, stereo.a)
            float bagAmt = clamp(st.a, 0.0, 1.0) * clamp(Ip.y, 0.0, 1.0);
            if (bagAmt > 0.001) {
                float localDipB = max(0.0, lumaOf(wide) - lum0);
                float trough = smoothstep(0.0, 0.030, localDipB);
                res = mix(res, wide, trough * bagAmt * 0.72);
                res += (1.0 - smoothstep(0.12, 0.82, lum0)) * bagAmt * 0.11;
            }
            // Forehead & glabella horizontal creases (makeup.a)
            float fhWrAmt = clamp(mk.a, 0.0, 1.0) * clamp(Ip.x, 0.0, 1.0) * skin;
            if (fhWrAmt > 0.001) {
                float3 upF = uPrev.sample(SMP, uv + float2(0.0, -uTexel.y * 3.5)).rgb;
                float3 dnF = uPrev.sample(SMP, uv + float2(0.0,  uTexel.y * 3.5)).rgb;
                float3 vRef = 0.5 * (upF + dnF);
                float hLine = smoothstep(0.004, 0.028, lumaOf(vRef - res));
                res = mix(res, mix(wide, vRef, 0.6), hLine * fhWrAmt * 0.85);
                res += hLine * fhWrAmt * 0.012;
            }
            // Lip vertical creases & dry flakes (makeup.r)
            float lipWrAmt = clamp(mk.r, 0.0, 1.0) * clamp(Ip.z, 0.0, 1.0);
            if (lipWrAmt > 0.001) {
                float3 smoothLip = mix(res, lo, lipWrAmt * 0.55);
                float flake = smoothstep(0.03, 0.14, abs(lumaOf(res - lo)));
                res = mix(smoothLip, lo, flake * lipWrAmt * 0.45);
            }
            float chinMask = clamp(und.g, 0.0, 1.0) * Dp.x;
            if (chinMask > 0.001) {
                float chinShadow = (1.0 - smoothstep(0.0, 0.55, lum0)) * chinMask;
                res += chinShadow * 0.20;
                res.r += chinShadow * 0.012;
            }

            return float4(clamp(res, 0.0, 1.0), 1.0);
        }

        // ======================= Pass 5: LayerBlend Makeup, Stereo, Eyes/Teeth, Hair, Body =======================
        fragment float4 fs_pass_blend(VOut in [[stage_in]],
            texture2d<float> uPrev     [[texture(0)]],
            texture2d<float> uBlur     [[texture(1)]],
            texture2d<float> uBlurWide [[texture(2)]],
            texture2d<float> uMask     [[texture(3)]],
            texture2d<float> uUnder    [[texture(4)]],
            texture2d<float> uWrinkle  [[texture(5)]],
            texture2d<float> uFaceIdx  [[texture(6)]],
            texture2d<float> uMakeup   [[texture(7)]],
            texture2d<float> uDetail   [[texture(8)]],
            texture2d<float> uScene    [[texture(9)]],
            texture2d<float> uStereo   [[texture(10)]],
            constant CompU& U          [[buffer(0)]],
            constant Faces& FP         [[buffer(1)]],
            constant Pal& PAL          [[buffer(2)]]) {

            float2 uv = in.uv;
            float2 uTexel = float2(U.texelx, U.texely);

            float3 res = uPrev.sample(SMP, uv).rgb;
            float3 lo = uBlur.sample(SMP, uv).rgb;
            float3 wide = uBlurWide.sample(SMP, uv).rgb;
            float4 m = uMask.sample(SMP, uv);
            float4 und = uUnder.sample(SMP, uv);
            float4 wr = uWrinkle.sample(SMP, uv);
            float4 mk = uMakeup.sample(SMP, uv);
            float4 dt = uDetail.sample(SMP, uv);
            float4 sc = uScene.sample(SMP, uv);
            float4 st = uStereo.sample(SMP, uv);

            float hasFace = 0.0;
            int fi = faceIndexFromCode(uFaceIdx.sample(SMP_NEAREST, uv).r, hasFace);
            float4 Bp = FP.b[fi] * hasFace;
            float4 Ep = FP.e[fi] * hasFace;
            float4 Fp = FP.f[fi] * hasFace;
            float4 Gp = FP.g[fi] * hasFace;
            float4 Hp = FP.h[fi] * hasFace;
            float4 Jp = FP.j[fi] * hasFace;

            int mkMode = int(clamp(Hp.w + 0.5, 0.0, 5.0)); // 0=auto, 1=Normal, 2=Multiply, 3=Screen, 4=Darken, 5=Lighten
            int mulMode = (mkMode == 0) ? 1 : (mkMode - 1);

            // 5a. FaceStereo (3D contour: Screen highlight on bridge/forehead/chin + Multiply shadow on sides)
            float stereoAmt = clamp(Gp.x, 0.0, 1.0);
            if (stereoAmt > 0.001) {
                float hiM = clamp(st.r, 0.0, 1.0) * stereoAmt;
                float shM = clamp(st.g, 0.0, 1.0) * stereoAmt;
                if (hiM > 0.001) {
                    float protect = 1.0 - smoothstep(0.72, 0.96, lumaOf(res));
                    float3 hiTone = clamp(res * 1.18 + float3(0.05, 0.045, 0.04), 0.0, 1.0);
                    res = applyLayerBlend(2, res, hiTone, hiM * 0.24 * protect); // Screen
                }
                if (shM > 0.001) {
                    float3 shTone = float3(0.84, 0.80, 0.78);
                    res = applyLayerBlend(1, res, shTone, shM * 0.36); // Multiply
                }
            }

            // 5b. Makeup with LayerBlend modes
            int li = int(clamp(Ep.x + 0.5, 0.0, 5.0));
            int bi = int(clamp(Ep.w + 0.5, 0.0, 3.0));
            float3 lipC = PAL.lip[li].rgb;
            float3 blushC = PAL.blush[bi].rgb;

            float lipAmt = clamp(Ep.y, 0.0, 1.0) * clamp(mk.r, 0.0, 1.0);
            if (lipAmt > 0.001) {
                float3 lc = tinted(lipC, lumaOf(res));
                // Multiply carries lip texture naturally; Normal fills stronger pigment
                float3 mulLip = applyLayerBlend(mulMode, res, clamp(lipC * 1.25, 0.0, 1.0), lipAmt * 0.48);
                res = mix(mulLip, lc, lipAmt * 0.36);
            }

            float blushAmt = clamp(Ep.z, 0.0, 1.0) * clamp(mk.g, 0.0, 1.0);
            if (blushAmt > 0.001) {
                float3 bc = clamp(blushC * 1.18 + 0.12, 0.0, 1.0);
                res = applyLayerBlend(mulMode, res, bc, blushAmt * 0.34);
            }

            float eyeShadow = clamp(Fp.x, 0.0, 1.0) * clamp(mk.b, 0.0, 1.0);
            if (eyeShadow > 0.001) {
                float3 shadeTone = float3(0.76, 0.71, 0.74);
                res = applyLayerBlend(mulMode, res, shadeTone, eyeShadow * 0.52);
            }

            float lashAmt = clamp(Fp.y, 0.0, 1.0) * clamp(dt.b, 0.0, 1.0);
            if (lashAmt > 0.001) {
                float3 darkLash = float3(0.18, 0.16, 0.18);
                res = applyLayerBlend(3, res, darkLash, lashAmt * 0.36); // Darken
            }

            // 5b2. Eyebrow richness & definition (brow mask packed in uFaceIdx.g, sampled smoothly)
            float browMask = clamp(uFaceIdx.sample(SMP, uv).g, 0.0, 1.0);
            float browAmt = clamp(Jp.y, 0.0, 1.0) * browMask;
            if (browAmt > 0.001) {
                float hairTone = 1.0 - smoothstep(0.35, 0.78, lumaOf(res));
                float3 richBrow = mix(res * 0.62, float3(0.16, 0.13, 0.12), 0.35);
                res = applyLayerBlend(1, res, richBrow, browAmt * (0.28 + 0.30 * hairTone)); // Multiply
            }

            // 5c. EyeWhiten (sclera mask m.a: remove yellow/red veins and brighten gently)
            float eyeWhitenAmt = clamp(Gp.y, 0.0, 1.0) * clamp(m.a, 0.0, 1.0);
            if (eyeWhitenAmt > 0.001) {
                float sl = lumaOf(res);
                float3 neutralWhite = float3(sl) * 1.06 + float3(0.025, 0.028, 0.032);
                res = mix(res, clamp(neutralWhite, 0.0, 1.0), eyeWhitenAmt * 0.65);
            }

            // 5d. IrisEditing + Eye clarity & brightness (iris mask und.b, full eye m.g)
            float irisMask = clamp(und.b, 0.0, 1.0);
            float eyeMask = clamp(m.g, 0.0, 1.0);
            float irisAmt = clamp(Gp.z, 0.0, 1.0);
            if ((eyeMask > 0.001 && max(Bp.y, Bp.z) > 0.001) || (irisMask > 0.001 && irisAmt > 0.001)) {
                float2 tx = uTexel * 1.5;
                float3 n4 = 0.25 * (
                    uPrev.sample(SMP, uv + float2(tx.x, 0.0)).rgb +
                    uPrev.sample(SMP, uv - float2(tx.x, 0.0)).rgb +
                    uPrev.sample(SMP, uv + float2(0.0, tx.y)).rgb +
                    uPrev.sample(SMP, uv - float2(0.0, tx.y)).rgb);
                float lumE = lumaOf(res);
                float sharpStr = Bp.z * 2.1 + irisAmt * 1.6 * irisMask;
                float3 eyeC = res + (res - n4) * sharpStr;
                eyeC += (1.0 - smoothstep(0.1, 0.75, lumE)) * Bp.y * 0.10;
                if (irisAmt > 0.001 && irisMask > 0.001) {
                    // Boost iris saturation + subtle limbal ring darkening near iris edge
                    float il = lumaOf(eyeC);
                    eyeC = mix(float3(il), eyeC, 1.0 + irisAmt * 0.35);
                    float catchlight = smoothstep(0.55, 0.90, il) * irisAmt * 0.16;
                    eyeC = applyLayerBlend(2, eyeC, float3(1.0), catchlight); // Screen catchlight
                    float limbal = smoothstep(0.15, 0.45, irisMask) * (1.0 - smoothstep(0.55, 0.85, irisMask));
                    eyeC = applyLayerBlend(1, eyeC, float3(0.72), limbal * irisAmt * 0.40);
                }
                float w = clamp(max(eyeMask * max(Bp.y, Bp.z) * 1.25, irisMask * irisAmt), 0.0, 1.0);
                res = mix(res, clamp(eyeC, 0.0, 1.0), w);
            }

            // 5d2. Red-eye flash removal (pupil/iris mask und.b)
            float redEyeAmt = clamp(Jp.x, 0.0, 1.0) * irisMask;
            if (redEyeAmt > 0.001) {
                float redEx = max(0.0, res.r - 0.55 * (res.g + res.b));
                float isRed = smoothstep(0.05, 0.22, redEx);
                float neutralPupil = min(res.g, res.b) * 0.72;
                res = mix(res, float3(neutralPupil), isRed * redEyeAmt * 0.92);
            }

            // 5e. Teeth whitening & TeethRefine (inter-tooth gap softening via horizontal neighbors)
            float teethMask = clamp(m.b, 0.0, 1.0);
            float teethRefAmt = clamp(Gp.w, 0.0, 1.0) * clamp(wr.a, 0.0, 1.0);
            if (teethRefAmt > 0.001) {
                float3 lt = uPrev.sample(SMP, uv + float2(-uTexel.x * 2.5, 0.0)).rgb;
                float3 rt = uPrev.sample(SMP, uv + float2( uTexel.x * 2.5, 0.0)).rgb;
                float3 brightNeighbor = max(lt, rt);
                float gap = smoothstep(0.02, 0.14, lumaOf(brightNeighbor - res));
                res = applyLayerBlend(4, res, mix(res, brightNeighbor, 0.72), gap * teethRefAmt * 0.70); // Lighten
            }
            if (teethMask > 0.001 && Bp.w > 0.001) {
                float tl = lumaOf(res);
                float3 tc = mix(res, float3(tl) * 1.04 + 0.015, 0.55);
                tc += 0.045 * smoothstep(0.10, 0.60, tl);
                res = mix(res, clamp(tc, 0.0, 1.0), clamp(teethMask * Bp.w, 0.0, 1.0));
            }

            // 5f. Glasses glare
            float glare = clamp(Fp.w, 0.0, 1.0) * clamp(dt.g, 0.0, 1.0);
            if (glare > 0.001) {
                float lum = lumaOf(res);
                float sat = max(res.r, max(res.g, res.b)) - min(res.r, min(res.g, res.b));
                float white = smoothstep(0.62, 0.88, lum) * (1.0 - smoothstep(0.05, 0.18, sat));
                float3 restore = mix(wide, float3(lumaOf(wide)) * 1.01, 0.35);
                res = mix(res, restore, glare * white * 0.90);
                res *= 1.0 - clamp(0.34 * glare * white, 0.0, 0.34);
            }

            // 5g. Stray hair
            float stray = clamp(Fp.z, 0.0, 1.0) * clamp(dt.r, 0.0, 1.0);
            if (stray > 0.001) {
                float strand = smoothstep(0.012, 0.07, length(res - lo));
                res = mix(res, lo, stray * strand * 0.55);
            }

            // 5h. HairGloss, HairSmooth, GrayHairRemove & HairSeam
            float hairMask = clamp(sc.g, 0.0, 1.0);
            float hairSmoothAmt = clamp(U.hairSmooth, 0.0, 1.0) * hairMask;
            if (hairSmoothAmt > 0.001) {
                float hEdge = 1.0 - smoothstep(0.06, 0.18, length(res - wide));
                res = mix(res, lo, hairSmoothAmt * 0.48 * hEdge);
            }
            float grayHairAmt = clamp(U.grayHairRemove, 0.0, 1.0) * hairMask;
            if (grayHairAmt > 0.001) {
                float hlG = lumaOf(res);
                float satG = (max(res.r, max(res.g, res.b)) - min(res.r, min(res.g, res.b)));
                float silverStrand = smoothstep(0.06, 0.22, hlG - lumaOf(wide)) * (1.0 - smoothstep(0.08, 0.24, satG));
                float3 darkHairTarget = min(wide, lo) * 0.82;
                res = applyLayerBlend(3, res, darkHairTarget, silverStrand * grayHairAmt * 0.88);
            }
            float hairGlossAmt = clamp(max(Hp.x, U.hairGlossGlobal), 0.0, 1.0) * hairMask;
            if (hairGlossAmt > 0.001) {
                float hl = lumaOf(res);
                float band = smoothstep(0.14, 0.45, hl) * (1.0 - smoothstep(0.75, 0.98, hl));
                float strandDet = clamp(lumaOf(res - lo) * 2.5 + 0.35, 0.0, 1.0);
                float3 glossTint = clamp(res * 1.25 + float3(0.06), 0.0, 1.0);
                res = applyLayerBlend(2, res, glossTint, hairGlossAmt * band * strandDet * 0.38); // Screen
            }
            float hairSeamAmt = clamp(Hp.y, 0.0, 1.0) * clamp(und.a, 0.0, 1.0);
            if (hairSeamAmt > 0.001) {
                // Darken bright exposed scalp line toward surrounding darker hair tone
                float scalp = smoothstep(0.04, 0.20, lumaOf(res - wide));
                float3 darkHair = min(wide, lo) * 0.85;
                res = applyLayerBlend(3, res, darkHair, scalp * hairSeamAmt * 0.78); // Darken
            }

            // 5i. Hand / Body skin retouching + Hand vein softening (bodySkin channel sc.a, excluding face mask)
            float bodySkin = clamp(sc.a, 0.0, 1.0) * (1.0 - clamp(m.r, 0.0, 1.0));
            float bodyAmt = clamp(U.bodySkinSmooth, 0.0, 1.0) * bodySkin;
            if (bodyAmt > 0.001) {
                float bFlat = 1.0 - smoothstep(0.04, 0.12, length(lo - wide));
                float3 bSmooth = mix(res, lo, bodyAmt * 0.52 * bFlat);
                float3 bEven = mix(bSmooth, wide, bodyAmt * 0.16 * bFlat);
                res = bEven;
            }
            float veinAmt = clamp(U.handVeins, 0.0, 1.0) * bodySkin;
            if (veinAmt > 0.001) {
                // Veins appear as darker blue-green troughs relative to surrounding hand skin
                float dipV = smoothstep(0.01, 0.06, lumaOf(wide - res));
                float coolTint = smoothstep(-0.02, 0.06, (res.b + res.g) * 0.5 - res.r + 0.12);
                res = mix(res, wide, dipV * (0.55 + 0.45 * coolTint) * veinAmt * 0.78);
            }

            // 5j. Clothes wrinkle smoothing, lint/dust removal, and chroma-only moire suppression
            float clothesMask = clamp(sc.b, 0.0, 1.0);
            float clothes = clothesMask * clamp(U.clothesSmooth, 0.0, 1.0);
            if (clothes > 0.001) {
                float3 smoothC = mix(res, wide, 0.55);
                smoothC += (res - lo) * 0.32;
                res = mix(res, smoothC, clothes);
            }
            float lintAmt = clothesMask * clamp(U.clothesLint, 0.0, 1.0);
            if (lintAmt > 0.001) {
                // Suppress bright/dark small speck outliers (lint/dust/hair on garments)
                float speck = smoothstep(0.06, 0.20, length(res - lo));
                res = mix(res, lo, speck * lintAmt * 0.88);
            }
            float moireAmt = clothesMask * clamp(U.clothesMoire, 0.0, 1.0);
            if (moireAmt > 0.001) {
                // Chroma-only smoothing preserves sharp fabric weave luminance while killing rainbow moire
                float lCur = lumaOf(res);
                float lWide = max(lumaOf(wide), 1e-4);
                float3 chromaSmooth = clamp(wide * (lCur / lWide), 0.0, 1.0);
                res = mix(res, chromaSmooth, moireAmt * 0.85);
            }

            return float4(clamp(res, 0.0, 1.0), 1.0);
        }

        // ======================= Pass 6: LensBlur Bokeh, BgReplace, Studio Light, Glow, Pro Grade, HSL, RealGrain =======================
        fragment float4 fs_pass_final(VOut in [[stage_in]],
            texture2d<float> uPrev     [[texture(0)]],
            texture2d<float> uBlur     [[texture(1)]],
            texture2d<float> uBlurWide [[texture(2)]],
            texture2d<float> uMask     [[texture(3)]],
            texture2d<float> uSrc      [[texture(4)]],
            texture2d<float> uScene    [[texture(5)]],
            texture2d<float> uNoise    [[texture(6)]],
            texture2d<float> uBgTex    [[texture(7)]],
            constant CompU& U          [[buffer(0)]],
            constant HSL& H            [[buffer(1)]]) {

            float2 uv = in.uv;
            float2 uTexel = float2(U.texelx, U.texely);
            float2 uSize = float2(U.sizex, U.sizey);

            if (U.showOrig > 0.5 || uv.x < U.split) {
                return float4(uSrc.sample(SMP, uv).rgb, 1.0);
            }

            float3 col = uPrev.sample(SMP, uv).rgb;
            float3 lo = uBlur.sample(SMP, uv).rgb;
            float3 wide = uBlurWide.sample(SMP, uv).rgb;
            float skin = clamp(uMask.sample(SMP, uv).r, 0.0, 1.0);
            float4 sc = uScene.sample(SMP, uv);
            float personMask = clamp(sc.r, 0.0, 1.0);
            float hairMask = clamp(sc.g, 0.0, 1.0);
            float feather = clamp(U.bgEdgeFeather, 0.0, 1.0);
            float pLo = mix(0.28, 0.42, feather);
            float pHi = mix(0.62, 0.72, feather);
            float personW = smoothstep(pLo, pHi, max(personMask, hairMask * 0.92));

            // 6a. White balance & pro colour grade (Exposure, Contrast, Highlights, Shadows, Whites, Blacks, Dehaze, Vibrance, Texture, Clarity)
            col.r += U.temp * 0.16;
            col.b -= U.temp * 0.16;
            col.g += U.tint * 0.10;
            col.r -= U.tint * 0.05;
            col.b -= U.tint * 0.05;
            col *= exp2(U.exposure);

            // Dehaze (dark-channel atmospheric contrast & saturation recovery)
            if (abs(U.dehaze) > 0.001) {
                float darkC = min(col.r, min(col.g, col.b));
                float haze = smoothstep(0.15, 0.95, darkC);
                col = (col - haze * U.dehaze * 0.14) * (1.0 + U.dehaze * 0.22);
            }

            // Vibrance (skin-protected smart saturation boost for muted colors)
            if (abs(U.vibrance) > 0.001) {
                float mxV = max(col.r, max(col.g, col.b));
                float mnV = min(col.r, min(col.g, col.b));
                float curSat = mxV > 1e-4 ? (mxV - mnV) / mxV : 0.0;
                float lv = lumaOf(col);
                float vibW = (1.0 - curSat) * (1.0 - 0.55 * skin);
                col = mix(float3(lv), col, clamp(1.0 + U.vibrance * 0.85 * vibW, 0.0, 2.0));
            }

            float lg = lumaOf(col);
            col = mix(float3(lg), col, clamp(1.0 + U.sat, 0.0, 2.0));
            col = (col - 0.42) * (1.0 + U.contrast * 0.65) + 0.42;
            float lg2 = lumaOf(col);
            col += U.highlights * smoothstep(0.5, 1.0, lg2) * 0.28;
            col += U.shadows * (1.0 - smoothstep(0.0, 0.5, lg2)) * 0.22;
            col += U.whites * smoothstep(0.72, 1.0, lg2) * 0.24;
            col += U.blacks * (1.0 - smoothstep(0.0, 0.28, lg2)) * 0.20;
            col += (col - lo) * U.clarity * 0.9 * (1.0 - 0.55 * skin);
            if (abs(U.textureAmt) > 0.001) {
                float3 fineHi = col - mix(lo, col, 0.5);
                col += fineHi * U.textureAmt * 1.15 * (1.0 - 0.35 * skin);
            }
            col = clamp(col, 0.0, 1.0);

            // 6a2. 8-Band HSL Color Mixer (Red, Orange, Yellow, Green, Aqua, Blue, Purple, Magenta)
            float hslEnergy = 0.0;
            for (int k = 0; k < 8; k++) {
                hslEnergy += abs(H.band[k].x) + abs(H.band[k].y) + abs(H.band[k].z);
            }
            if (hslEnergy > 0.001) {
                float3 hsl = rgb2hsl(col);
                float satGate = smoothstep(0.03, 0.14, hsl.y);
                if (satGate > 0.001) {
                    const float centers[8] = { 0.0, 0.0833, 0.1667, 0.3333, 0.5000, 0.6667, 0.7778, 0.8889 };
                    const float widths[8]  = { 0.095, 0.085, 0.11,   0.14,   0.14,   0.12,   0.11,   0.11 };
                    float dH = 0.0, dS = 0.0, dL = 0.0;
                    for (int k = 0; k < 8; k++) {
                        float dist = abs(hsl.x - centers[k]);
                        dist = min(dist, 1.0 - dist);
                        float w = max(0.0, 1.0 - dist / widths[k]);
                        w = w * w * (3.0 - 2.0 * w);
                        dH += H.band[k].x * w;
                        dS += H.band[k].y * w;
                        dL += H.band[k].z * w;
                    }
                    hsl.x = fract(hsl.x + dH * 0.085 * satGate);
                    hsl.y = clamp(hsl.y * (1.0 + dS * 0.90 * satGate), 0.0, 1.0);
                    hsl.z = clamp(hsl.z + dL * 0.25 * satGate * (1.0 - abs(2.0 * hsl.z - 1.0)), 0.0, 1.0);
                    col = hsl2rgb(hsl);
                }
            }

            // 6b. Background Replacement (Solid / Studio Gradient / Custom Image) OR Bokeh / Dim / Clean
            int bgMode = int(clamp(U.bgReplaceMode + 0.5, 0.0, 3.0));
            if (bgMode > 0 && personW < 0.995) {
                float3 newBg;
                if (bgMode == 1) {
                    newBg = float3(U.bgColorR, U.bgColorG, U.bgColorB);
                } else if (bgMode == 2) {
                    float rad = clamp(length((uv - float2(0.5, 0.38)) * float2(1.15, 1.0)) * 1.25, 0.0, 1.0);
                    newBg = mix(float3(U.bgColorR, U.bgColorG, U.bgColorB),
                                float3(U.bgColor2R, U.bgColor2G, U.bgColor2B), smoothstep(0.0, 1.0, rad));
                } else {
                    newBg = uBgTex.sample(SMP, uv).rgb;
                }
                // Subtle edge decontamination in hair/shoulder transition band
                float edgeBand = personW * (1.0 - personW) * 4.0;
                float3 fgClean = mix(col, mix(col, newBg, 0.12), edgeBand * (0.3 + 0.5 * feather));
                col = mix(newBg, fgClean, personW);
            } else {
                float bokehAmt = max(clamp(U.bgBlur, 0.0, 1.0), clamp(U.lensBlur, 0.0, 1.0));
                if (bokehAmt + U.bgDim + U.bgClean > 0.001) {
                    float3 bg = col;
                    if (bokehAmt > 0.001 && personW < 0.995) {
                        // 16-tap Vogel disc kernel with foreground bleed rejection
                        float maxRadPx = (4.0 + 18.0 * bokehAmt) * (max(uSize.x, uSize.y) / 1200.0);
                        float2 radUV = float2(maxRadPx * uTexel.x, maxRadPx * uTexel.y);
                        float3 acc = float3(0.0);
                        float wSum = 0.0;
                        for (int k = 0; k < 16; k++) {
                            float fk = float(k) + 0.5;
                            float r = sqrt(fk / 16.0);
                            float theta = fk * 2.39996323; // golden angle
                            float2 off = float2(cos(theta), sin(theta)) * r * radUV;
                            float2 suv = clamp(uv + off, 0.0, 1.0);
                            float sp = uScene.sample(SMP, suv).r;
                            float bgWeight = 1.0 - smoothstep(0.25, 0.60, sp);
                            float3 scCol = uPrev.sample(SMP, suv).rgb;
                            float hiBoost = 1.0 + clamp(U.lensBlur, 0.0, 1.0) * smoothstep(0.72, 0.96, lumaOf(scCol)) * 0.65;
                            float w = bgWeight * hiBoost;
                            acc += scCol * w;
                            wSum += w;
                        }
                        float3 discBg = (wSum > 0.05) ? (acc / wSum) : wide;
                        float3 bokehBg = mix(discBg, wide, 0.25 * clamp(U.bgBlur, 0.0, 1.0));
                        bg = mix(col, bokehBg, bokehAmt * 0.94);
                    }
                    bg *= 1.0 - clamp(U.bgDim, 0.0, 1.0) * 0.55;
                    float3 neutral = float3(lumaOf(bg)) * 0.95 + 0.015;
                    bg = mix(bg, neutral, clamp(U.bgClean, 0.0, 1.0) * 0.75);
                    col = mix(bg, col, personW);
                }
            }

            // 6c. Studio key & rim light (highlight-protected Screen/Normal/Lighten)
            if (U.studioLight > 0.001) {
                float g;
                if (U.studioDir < 0.5) {
                    g = 1.0 - clamp(length((uv - float2(0.5, 0.42)) * float2(1.25, 1.0)) * 1.45, 0.0, 1.0);
                } else if (U.studioDir < 1.5) {
                    g = clamp(1.0 - uv.x, 0.0, 1.0);
                } else {
                    g = clamp(uv.x, 0.0, 1.0);
                }
                float key = smoothstep(0.0, 1.0, g) * clamp(U.studioLight, 0.0, 1.0) * personW;
                float hl = clamp(lumaOf(col), 0.0, 1.0);
                float protect = 1.0 - smoothstep(0.55, 0.95, hl);
                int sMode = int(clamp(U.studioBlendMode + 0.5, 0.0, 3.0));
                if (sMode == 2 || sMode == 0) {
                    float3 warmKey = clamp(col * 1.18 + float3(0.08, 0.075, 0.07), 0.0, 1.0);
                    col = applyLayerBlend(2, col, warmKey, key * 0.28 * protect); // Screen
                } else if (sMode == 3) {
                    float3 warmKey = clamp(col + float3(0.14, 0.135, 0.125), 0.0, 1.0);
                    col = applyLayerBlend(4, col, warmKey, key * 0.32 * protect); // Lighten
                } else {
                    col = col * (1.0 + key * 0.12 * protect) + key * (0.015 + 0.07 * (1.0 - hl)) * protect;
                }

                float pR = uScene.sample(SMP, uv + float2(uTexel.x * 3.0, 0.0)).r;
                float pU = uScene.sample(SMP, uv + float2(0.0, uTexel.y * 3.0)).r;
                float edge = clamp(abs(personMask - pR) + abs(personMask - pU), 0.0, 1.0);
                float rimSide = U.studioDir < 1.5 ? g : (U.studioDir < 2.5 ? clamp(uv.x, 0.0, 1.0) : clamp(1.0 - uv.x, 0.0, 1.0));
                float inside = smoothstep(0.55, 0.90, personMask);
                float rim = smoothstep(0.03, 0.32, edge) * clamp(U.studioLight, 0.0, 1.0) * inside;
                col = applyLayerBlend(2, col, float3(1.0, 0.985, 0.96),
                    rim * 0.14 * (0.35 + 0.65 * rimSide) * (1.0 - smoothstep(0.6, 0.95, lumaOf(col))));
            }

            // 6d. Glow (dreamy highlight bloom via Screen blend)
            if (U.glow > 0.001) {
                float wl = lumaOf(wide);
                float3 bloom = wide * smoothstep(0.45, 0.92, wl);
                col = applyLayerBlend(2, col, clamp(bloom * 1.15, 0.0, 1.0), clamp(U.glow, 0.0, 1.0) * 0.55);
            }

            // 6e. Vignette
            float2 d = (uv - float2(0.5)) * float2(uSize.x / max(uSize.y, 1.0), 1.0);
            float vig = smoothstep(0.35, 1.05, length(d) * 1.55);
            col *= 1.0 - U.vignette * vig * 0.85;

            // 6f. Film grain (RealGrain: BT.601 YUV + Catmull-Rom)
            if (U.grain > 0.001) {
                col = clamp(col, 0.0, 1.0);
                float Y = 0.257 * col.r + 0.504 * col.g + 0.098 * col.b;
                float V = 0.439 * col.r - 0.368 * col.g - 0.071 * col.b;
                float Uc = -0.148 * col.r - 0.291 * col.g + 0.439 * col.b;
                float2 nIdx = fmod(uv * uSize + float2(U.seed), 1024.0) / 1024.0;
                float3 noise = (sampleCatmullRom(uNoise, nIdx, float2(1024.0)).rgb - 0.5) * 2.0 * (U.grain * GRAIN_THRESHOLD);
                noise *= GRAIN_STRENGTH;
                Y = clamp(Y + noise.r, 0.0, 219.06 / 255.0);
                V = clamp(V + noise.g, -111.96 / 255.0, 111.96 / 255.0);
                Uc = clamp(Uc + noise.b, -111.92 / 255.0, 111.92 / 255.0);
                col = float3(1.164 * Y + 1.596 * V, 1.164 * Y - 0.813 * V - 0.391 * Uc, 1.164 * Y + 2.018 * Uc);
            }

            return float4(clamp(col, 0.0, 1.0), 1.0);
        }
        """
    }
}
