// Metal Shading Language port of the web WebGL2 pipeline (web/js/gl/shaders.js).
// Same five passes, same formulas: mesh warp, quarter-res 3x3 median and
// separable gaussian, and the composite (masks, spotless, frequency-separation
// retouch, makeup, hair/glare, clothes, eyes/teeth, grade, background + studio
// light, vignette + RealGrain, before/after split).
//
// The Evoto-derived constants come from Retouch.EvotoConsts and are
// interpolated into the source here, exactly as shaders.js does with
// EVOTO_CONSTS, so the Metal and WebGL2 renderers never drift.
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

    /// The complete MSL source for the pipeline, with constants substituted.
    static func source(_ k: Retouch.EvotoConsts = Retouch.evotoConsts) -> String {
        """
        #include <metal_stdlib>
        using namespace metal;

        constexpr sampler SMP(address::clamp_to_edge, filter::linear);
        constexpr sampler SMP_REPEAT(address::repeat, filter::linear);

        constant float LUMA_R = 0.2126;
        constant float LUMA_G = 0.7152;
        constant float LUMA_B = 0.0722;
        constant float3 LUMA = float3(LUMA_R, LUMA_G, LUMA_B);

        // Evoto-derived constants (values are XynxPix choices; see EVOTO_CONSTS).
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

        struct VOut { float4 pos [[position]]; float2 uv; };

        // ---- uniform blocks (flat float layout, matched by the Swift renderer) ----
        struct CompU {
            float texelx, texely, sizex, sizey, split, showOrig, seed;
            float exposure, contrast, highlights, shadows, temp, tint, sat, clarity, vignette, grain;
            float bgBlur, bgDim, bgClean, studioLight, studioDir, clothesSmooth;
        };
        struct Faces { float4 a[6]; float4 b[6]; float4 c[6]; float4 d[6]; float4 e[6]; float4 f[6]; };
        struct Pal { float4 lip[6]; float4 blush[4]; };

        float lumaOf(float3 c){ return dot(c, LUMA); }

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
            // Warp mesh positions follow the WebGL convention (clip y = 2v-1,
            // v = 0 at the image top). Metal's clip y = +1 is the target's top
            // row, so negate y to keep v = 0 on the top row.
            float2 p = positions[vid];
            o.pos = float4(p.x, -p.y, 0.0, 1.0);
            o.uv = uvs[vid];
            return o;
        }

        // ======================= mesh warp =======================
        fragment float4 fs_mesh(VOut in [[stage_in]], texture2d<float> uTex [[texture(0)]]) {
            return float4(uTex.sample(SMP, in.uv).rgb, 1.0);
        }

        // ======================= separable gaussian =======================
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

        // ======================= 3x3 median (forgetful selection) =======================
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
            float hor = uStep.x;
            float ver = uStep.y;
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

        // ======================= RealGrain Catmull-Rom =======================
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

        float3 tinted(float3 tint, float l) {
            float tl = max(lumaOf(tint), 0.06);
            return tint * (max(l, 0.015) / tl);
        }

        // ======================= composite =======================
        fragment float4 fs_composite(VOut in [[stage_in]],
            texture2d<float> uWarp     [[texture(0)]],
            texture2d<float> uBlur     [[texture(1)]],
            texture2d<float> uMask     [[texture(2)]],
            texture2d<float> uSrc      [[texture(3)]],
            texture2d<float> uUnder    [[texture(4)]],
            texture2d<float> uWrinkle  [[texture(5)]],
            texture2d<float> uFaceIdx  [[texture(6)]],
            texture2d<float> uBlurWide [[texture(7)]],
            texture2d<float> uMakeup   [[texture(8)]],
            texture2d<float> uDetail   [[texture(9)]],
            texture2d<float> uScene    [[texture(10)]],
            texture2d<float> uNoise    [[texture(11)]],
            texture2d<float> uMedian   [[texture(12)]],
            constant CompU& U          [[buffer(0)]],
            constant Faces& FP         [[buffer(1)]],
            constant Pal& PAL          [[buffer(2)]]) {

            float2 uv = in.uv;
            float2 uTexel = float2(U.texelx, U.texely);
            float2 uSize = float2(U.sizex, U.sizey);

            if (U.showOrig > 0.5 || uv.x < U.split) {
                return float4(uSrc.sample(SMP, uv).rgb, 1.0);
            }

            float3 c  = uWarp.sample(SMP, uv).rgb;
            float3 lo = uBlur.sample(SMP, uv).rgb;
            float4 m  = uMask.sample(SMP, uv);
            float skin = clamp(m.r, 0.0, 1.0);

            // which person owns this pixel
            float code = uFaceIdx.sample(SMP, uv).r;
            float hasFace = step(0.001, code);
            int fi = int(clamp(code * 16.0 + 0.5, 1.0, 6.0)) - 1;
            float4 A = FP.a[fi] * hasFace;
            float4 Bp = FP.b[fi] * hasFace;
            float4 Cp = FP.c[fi] * hasFace;
            float4 Dp = FP.d[fi] * hasFace;
            float4 Ep = FP.e[fi] * hasFace;
            float4 Fp = FP.f[fi] * hasFace;

            // Edge guard: a real blemish is small, so the narrow and wide blurs
            // agree at its centre; at a structural edge (glasses frame, face
            // outline, fingers, hairline) they disagree. Fade skin retouch
            // there so those edges are not filled in or smeared.
            float3 wide = uBlurWide.sample(SMP, uv).rgb;
            float flat = 1.0 - smoothstep(0.035, 0.11, length(lo - wide));
            float skinR = skin * flat;

            // spot removal (SpotlessProcessWithSkinMask)
            float3 res = c;
            float spotF = clamp(hasFace * skinR * Cp.x, 0.0, 1.0);
            // Isotropy test: a blemish differs from its surroundings in every
            // direction; a thin line (glasses frame, crease, finger edge)
            // matches its neighbours along the line. Sample 8 directions at a
            // blemish-sized radius and keep spot removal only for isolated spots.
            float isoW = 1.0;
            if (spotF > 0.0) {
                float r = max(3.0, 0.0045 * max(uSize.x, uSize.y));
                float lc = dot(c, LUMA);
                float dMin = 1e3, dMax = -1e3;
                for (int k = 0; k < 8; k++) {
                    float a = float(k) * 0.78539816;
                    float2 o = float2(cos(a), sin(a)) * r * uTexel;
                    float d = dot(uWarp.sample(SMP, uv + o).rgb, LUMA) - lc;
                    dMin = min(dMin, d); dMax = max(dMax, d);
                }
                // dark spot: all neighbours brighter (dMin > 0); bright spot: all darker.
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

            // skin high/low frequency retouch (RetouchHLFreqProcessSimple)
            if (skinR > 0.001) {
                float3 src = res;
                float3 base = uMedian.sample(SMP, uv).rgb;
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
                    ref = mix(ref, newBase, w) + resHigh * clamp(A.y, 0.0, 1.0);
                }
                float3 diff = clamp(ref - src, HL_DIFF_MIN, HL_DIFF_MAX);
                res = mix(src, src + diff, skinR);
            }
            res = mix(res, lo, A.z * 0.22 * skinR);

            // redness / blotch reduction inside skin
            float red = max(0.0, res.r - 0.5 * (res.g + res.b));
            res.r -= red * (A.w * 0.85) * skin;
            res.g += red * (A.w * 0.10) * skin;

            // wrinkles
            float3 wr = uWrinkle.sample(SMP, uv).rgb;
            float wAmt = clamp(wr.r * Cp.y + wr.g * Cp.z + wr.b * Cp.w, 0.0, 1.0);
            float crease = smoothstep(0.0, 0.02, dot(wide - res, LUMA));
            res = mix(res, wide, crease * wAmt * 0.85);
            res += crease * wAmt * 0.015;

            // makeup
            float3 mk = uMakeup.sample(SMP, uv).rgb;
            float3 dt = uDetail.sample(SMP, uv).rgb;
            int li = int(clamp(Ep.x + 0.5, 0.0, 5.0));
            int bi = int(clamp(Ep.w + 0.5, 0.0, 3.0));
            float3 lipC = PAL.lip[li].rgb;
            float3 blushC = PAL.blush[bi].rgb;

            float lipAmt = clamp(Ep.y, 0.0, 1.0) * clamp(mk.r, 0.0, 1.0);
            if (lipAmt > 0.001) {
                float3 lc = tinted(lipC, lumaOf(res));
                res = mix(res, lc, lipAmt * 0.68);
                res += (lc - float3(lumaOf(res))) * lipAmt * 0.12;
            }

            float blushAmt = clamp(Ep.z, 0.0, 1.0) * clamp(mk.g, 0.0, 1.0);
            if (blushAmt > 0.001) {
                float3 bc = tinted(blushC, lumaOf(res));
                res = mix(res, bc, blushAmt * 0.24);
                res += (bc - float3(lumaOf(res))) * blushAmt * 0.05;
            }

            float eyeShadow = clamp(Fp.x, 0.0, 1.0) * clamp(mk.b, 0.0, 1.0);
            if (eyeShadow > 0.001) {
                float3 shade = res * 0.80 + float3(0.012, 0.006, 0.010);
                res = mix(res, shade, eyeShadow * 0.55);
            }

            float lashAmt = clamp(Fp.y, 0.0, 1.0) * clamp(dt.b, 0.0, 1.0);
            if (lashAmt > 0.001) {
                res *= 1.0 - 0.30 * lashAmt;
                res.g -= 0.006 * lashAmt;
            }

            // glasses glare
            float glare = clamp(Fp.w, 0.0, 1.0) * clamp(dt.g, 0.0, 1.0);
            if (glare > 0.001) {
                float lum = lumaOf(res);
                float sat = max(res.r, max(res.g, res.b)) - min(res.r, min(res.g, res.b));
                float white = smoothstep(0.62, 0.88, lum) * (1.0 - smoothstep(0.05, 0.18, sat));
                float3 restore = mix(wide, float3(lumaOf(wide)) * 1.01, 0.35);
                res = mix(res, restore, glare * white * 0.90);
                res *= 1.0 - clamp(0.34 * glare * white, 0.0, 0.34);
            }

            // stray hair
            float stray = clamp(Fp.z, 0.0, 1.0) * clamp(dt.r, 0.0, 1.0);
            if (stray > 0.001) {
                float strand = smoothstep(0.012, 0.07, length(res - lo));
                res = mix(res, lo, stray * strand * 0.55);
            }

            // clothes
            float3 sc = uScene.sample(SMP, uv).rgb;
            float personMask = clamp(sc.r, 0.0, 1.0);
            float clothes = clamp(sc.b, 0.0, 1.0) * clamp(U.clothesSmooth, 0.0, 1.0);
            if (clothes > 0.001) {
                float3 smoothC = mix(res, wide, 0.55);
                smoothC += (res - lo) * 0.32;
                res = mix(res, smoothC, clothes);
            }

            // under-eye shadows
            float lum0 = dot(res, LUMA);
            float ue = clamp(uUnder.sample(SMP, uv).r, 0.0, 1.0) * Bp.x;
            res += (1.0 - smoothstep(0.0, 0.5, lum0)) * ue * 0.22;
            res.b -= ue * 0.03;

            // under-chin shadow
            float4 und = uUnder.sample(SMP, uv);
            float chinMask = clamp(und.g, 0.0, 1.0) * Dp.x;
            float chinShadow = (1.0 - smoothstep(0.0, 0.55, lum0)) * chinMask;
            res += chinShadow * 0.20;
            res.r += chinShadow * 0.012;

            // eyes: clarity + iris brightness
            float2 tx = uTexel * 1.6;
            float3 n4 = 0.25 * (
                uWarp.sample(SMP, uv + float2(tx.x, 0.0)).rgb +
                uWarp.sample(SMP, uv - float2(tx.x, 0.0)).rgb +
                uWarp.sample(SMP, uv + float2(0.0, tx.y)).rgb +
                uWarp.sample(SMP, uv - float2(0.0, tx.y)).rgb);
            float3 eyeC = res + (res - n4) * (Bp.z * 2.2);
            eyeC += (1.0 - smoothstep(0.1, 0.75, lum0)) * Bp.y * 0.10;
            float eyeAmt = clamp(m.g * max(Bp.y, Bp.z) * 1.25, 0.0, 1.0);
            res = mix(res, eyeC, eyeAmt);

            // teeth whitening
            float tl = dot(res, LUMA);
            float3 tc = mix(res, float3(tl) * 1.04 + 0.015, 0.55);
            tc += 0.045 * smoothstep(0.10, 0.60, tl);
            res = mix(res, tc, clamp(m.b * Bp.w, 0.0, 1.0));

            float3 col = res;

            // white balance
            col.r += U.temp * 0.16;
            col.b -= U.temp * 0.16;
            col.g += U.tint * 0.10;
            col.r -= U.tint * 0.05;
            col.b -= U.tint * 0.05;

            // exposure
            col *= exp2(U.exposure);

            // saturation
            float lg = dot(col, LUMA);
            col = mix(float3(lg), col, clamp(1.0 + U.sat, 0.0, 2.0));

            // contrast
            col = (col - 0.42) * (1.0 + U.contrast * 0.65) + 0.42;

            // highlights / shadows
            float lg2 = dot(col, LUMA);
            col += U.highlights * smoothstep(0.5, 1.0, lg2) * 0.28;
            col += U.shadows * (1.0 - smoothstep(0.0, 0.5, lg2)) * 0.22;

            // clarity
            col += (col - lo) * U.clarity * 0.9 * (1.0 - 0.55 * skin);

            // background
            float hairMask = clamp(sc.g, 0.0, 1.0);
            float personW = smoothstep(0.30, 0.62, max(personMask, hairMask * 0.92));
            if (U.bgBlur + U.bgDim + U.bgClean > 0.001) {
                // The wide blur near the subject has the subject's own colours
                // bled into it (dark hair/clothes smear into a ring). Measure how
                // much person lies within the blur footprint and ease the blur
                // off there, so the background stays clean right up to the edge.
                float nearP = 0.0;
                float2 asp = float2(uSize.y / max(uSize.x, 1.0), 1.0);
                // Smooth coverage estimate (mean over 3 rings x 12 directions,
                // rings rotated against each other) — a max over discrete taps
                // left faint silhouette echoes in the backdrop.
                for (int ring = 0; ring < 3; ring++) {
                    float rad = 0.012 + 0.014 * float(ring);
                    for (int k = 0; k < 12; k++) {
                        float a = (float(k) + 0.33 * float(ring)) * 0.52359878;
                        float2 dir = float2(cos(a), sin(a)) * asp;
                        nearP += uScene.sample(SMP, uv + dir * rad).r;
                    }
                }
                nearP /= 36.0;
                float blurAmt = clamp(U.bgBlur, 0.0, 1.0) * 0.92 * (1.0 - 0.85 * smoothstep(0.0, 0.45, nearP));
                float3 bg = mix(col, wide, blurAmt);
                // slight bloom of already-bright backdrop (was 0.30: whitened the whole set)
                bg += smoothstep(0.70, 0.98, lumaOf(wide)) * blurAmt * 0.05;
                bg *= 1.0 - clamp(U.bgDim, 0.0, 1.0) * 0.55;
                float3 neutral = float3(lumaOf(bg)) * 0.95 + 0.015;
                bg = mix(bg, neutral, clamp(U.bgClean, 0.0, 1.0) * 0.75);
                col = mix(bg, col, personW);
            }

            // studio light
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
                // Highlight-protected key: lifts mids/shadows, rolls off toward
                // white so already-bright skin does not wash out.
                float hl = clamp(lg2, 0.0, 1.0);
                float protect = 1.0 - smoothstep(0.55, 0.95, hl);
                col = col * (1.0 + key * 0.12 * protect) + key * (0.015 + 0.07 * (1.0 - hl)) * protect;

                float pR = uScene.sample(SMP, uv + float2(uTexel.x * 3.0, 0.0)).r;
                float pU = uScene.sample(SMP, uv + float2(0.0, uTexel.y * 3.0)).r;
                float edge = clamp(abs(personMask - pR) + abs(personMask - pU), 0.0, 1.0);
                float rimSide = U.studioDir < 1.5 ? g : (U.studioDir < 2.5 ? clamp(uv.x, 0.0, 1.0) : clamp(1.0 - uv.x, 0.0, 1.0));
                // Rim only on the inner side of the silhouette and never pushing
                // highlights to white (was a white fringe on hair edges).
                float inside = smoothstep(0.55, 0.90, personMask);
                float rim = smoothstep(0.03, 0.32, edge) * clamp(U.studioLight, 0.0, 1.0) * inside;
                col += rim * 0.035 * float3(1.0, 0.985, 0.96) * (0.35 + 0.65 * rimSide)
                     * (1.0 - smoothstep(0.6, 0.95, dot(col, LUMA)));
            }

            // vignette
            float2 d = (uv - float2(0.5)) * float2(uSize.x / max(uSize.y, 1.0), 1.0);
            float vig = smoothstep(0.35, 1.05, length(d) * 1.55);
            col *= 1.0 - U.vignette * vig * 0.85;

            // film grain (RealGrain)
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
