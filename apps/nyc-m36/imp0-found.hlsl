Texture2D<float4> uCsmMap0 : register(t0, space0);
SamplerState _uCsmMap0_sampler : register(s0, space0);
Texture2D<float4> uCsmMap1 : register(t1, space0);
SamplerState _uCsmMap1_sampler : register(s1, space0);
uniform float4 uCsmMisc;
uniform float4 uCsmData1;
uniform row_major float4x4 uCsmMat1;
uniform float4 uCsmData0;
uniform row_major float4x4 uCsmMat0;
Texture2D<float4> uShadeTex : register(t2, space0);
SamplerState _uShadeTex_sampler : register(s2, space0);
uniform float4 uShadeMapRect;
Texture2D<float4> uTreeEnvA : register(t3, space0);
SamplerState _uTreeEnvA_sampler : register(s3, space0);
Texture2D<float4> uTreeEnvB : register(t4, space0);
SamplerState _uTreeEnvB_sampler : register(s4, space0);
uniform float uTreeEnvBlend;
uniform float3 uTreeViewPos;
uniform float3 uTreeSunDir;
uniform float3 uTreeLightColor;
uniform float3 uTreeHemiGround;
uniform float3 uTreeHemiSky;
uniform float uTreeEnvIntensity;
uniform float uTreeEnvOn;
uniform float4 uHalfH;
uniform float4 uRowFoot;
uniform float2 uPictureSize;
Texture2D<float4> uAlb : register(t5, space0);
SamplerState _uAlb_sampler : register(s5, space0);
Texture2D<float4> uNoise : register(t6, space0);
SamplerState _uNoise_sampler : register(s6, space0);
uniform float uHalfWidth;
Texture2D<float4> uSurf : register(t7, space0);
SamplerState _uSurf_sampler : register(s7, space0);
uniform float uLinearForwardOut;
uniform float uShadowPass;

static float4 gl_FragCoord;
static float4 vView;
static float vAcross;
static float vShown;
static float4 vData;
static float3 vImpScale;
static float vImpYaw;
static float3 vWorld;
static float vViewDepth;
static float4 fragColor;
static float vShadowNdcZ;

struct SPIRV_Cross_Input
{
    float vAcross : TEXCOORD0;
    float4 vData : TEXCOORD1;
    float3 vImpScale : TEXCOORD2;
    float vImpYaw : TEXCOORD3;
    float3 vNycViewPos : TEXCOORD4;
    float vShadowNdcZ : TEXCOORD5;
    float vShown : TEXCOORD6;
    float4 vView : TEXCOORD7;
    float vViewDepth : TEXCOORD8;
    float3 vWorld : TEXCOORD9;
    float4 gl_FragCoord : SV_Position;
};

struct SPIRV_Cross_Output
{
    float4 fragColor : SV_Target0;
};

float mod(float x, float y)
{
    return x - y * floor(x / y);
}

float2 mod(float2 x, float2 y)
{
    return x - y * floor(x / y);
}

float3 mod(float3 x, float3 y)
{
    return x - y * floor(x / y);
}

float4 mod(float4 x, float4 y)
{
    return x - y * floor(x / y);
}

float hComp(float r)
{
    int i = int(r + 0.5f);
    float _1187;
    if (i == 0)
    {
        _1187 = uHalfH.x;
    }
    else
    {
        float _1196;
        if (i == 1)
        {
            _1196 = uHalfH.y;
        }
        else
        {
            float _1204;
            if (i == 2)
            {
                _1204 = uHalfH.z;
            }
            else
            {
                _1204 = uHalfH.w;
            }
            _1196 = _1204;
        }
        _1187 = _1196;
    }
    return _1187;
}

float fComp(float r)
{
    int i = int(r + 0.5f);
    float _1223;
    if (i == 0)
    {
        _1223 = uRowFoot.x;
    }
    else
    {
        float _1232;
        if (i == 1)
        {
            _1232 = uRowFoot.y;
        }
        else
        {
            float _1240;
            if (i == 2)
            {
                _1240 = uRowFoot.z;
            }
            else
            {
                _1240 = uRowFoot.w;
            }
            _1232 = _1240;
        }
        _1223 = _1232;
    }
    return _1223;
}

float3 b45srgbToLinear(float3 c)
{
    return lerp(c / 12.9200000762939453125f.xxx, pow(max(c + 0.054999999701976776123046875f.xxx, 0.0f.xxx) / 1.05499994754791259765625f.xxx, 2.400000095367431640625f.xxx), step(0.040449999272823333740234375f.xxx, c));
}

float4 tableNoise(Texture2D<float4> nt, SamplerState _nt_sampler, float2 p)
{
    float2 pv = p;
    float2 i = floor(pv);
    float2 f = pv - i;
    float2 u = (f * f) * (3.0f.xx - (f * 2.0f));
    float2 uv = frac(i * 0.00390625f) + ((u + 0.5f.xx) * 0.00390625f);
    return nt.SampleLevel(_nt_sampler, uv, 0.0f) * 0.0039215688593685626983642578125f;
}

float noise2D(Texture2D<float4> nt, SamplerState _nt_sampler, float2 p)
{
    float2 param = p;
    return tableNoise(nt, _nt_sampler, param).x;
}

float b45Noise2(Texture2D<float4> nt, SamplerState _nt_sampler, float2 p)
{
    float2 param = p;
    return noise2D(nt, _nt_sampler, param);
}

float b45SStep(float e0, float e1, float x)
{
    float d = e1 - e0;
    float t = clamp((x - e0) / ((abs(d) < 9.9999999747524270787835121154785e-07f) ? 9.9999999747524270787835121154785e-07f : d), 0.0f, 1.0f);
    return (t * t) * (3.0f - (2.0f * t));
}

float3 b45TurnYaw(float3 v, float yaw)
{
    float c = cos(yaw);
    float s = sin(yaw);
    return float3((v.x * c) + (v.z * s), v.y, (v.z * c) - (v.x * s));
}

float b45CsmIgn(float2 p)
{
    return frac(52.98291778564453125f * frac(dot(p, float2(0.067110560834407806396484375f, 0.005837149918079376220703125f))));
}

float2 b45CsmVogel(float fi, float n, float phi)
{
    float r = sqrt((fi + 0.5f) / n);
    float a = (fi * 2.3999631404876708984375f) + phi;
    return float2(cos(a), sin(a)) * r;
}

float b45CsmD1(float2 uv)
{
    float _205 = uCsmMap1.SampleLevel(_uCsmMap1_sampler, float2(uv.x, 1.0f - uv.y), 0.0f).x;
    return _205;
}

float b45CsmD0(float2 uv)
{
    float _191 = uCsmMap0.SampleLevel(_uCsmMap0_sampler, float2(uv.x, 1.0f - uv.y), 0.0f).x;
    return _191;
}

float nycSunCsmFactor(float3 wp, float3 N, float viewDepth)
{
    float sh = 1.0f;
    float3 sp = wp + (N * uCsmMisc.z);
    if (uCsmMisc.x > 0.5f)
    {
        bool _231 = viewDepth >= uCsmData1.x;
        bool _238;
        if (_231)
        {
            _238 = viewDepth < uCsmData1.y;
        }
        else
        {
            _238 = _231;
        }
        if (_238)
        {
            float4 sc = mul(float4(sp, 1.0f), uCsmMat1);
            float c = 1.0f;
            float3 r0 = float3(uCsmMat1[0].x, uCsmMat1[1].x, uCsmMat1[2].x);
            float3 r1 = float3(uCsmMat1[0].y, uCsmMat1[1].y, uCsmMat1[2].y);
            float3 r2 = float3(uCsmMat1[0].z, uCsmMat1[1].z, uCsmMat1[2].z);
            float3 uvS = float3(max(length(r0), 9.9999999747524270787835121154785e-07f), max(length(r1), 9.9999999747524270787835121154785e-07f), max(length(r2), 9.9999999747524270787835121154785e-07f));
            float2 param = gl_FragCoord.xy;
            float turn = b45CsmIgn(param) * 6.283185482025146484375f;
            float tx = 1.0f / (uvS.x * 2048.0f);
            float rad = tx * 3.0f;
            float acc = 0.0f;
            for (int k = 0; k < 12; k++)
            {
                float param_1 = float(k);
                float param_2 = 12.0f;
                float param_3 = turn;
                float2 of = b45CsmVogel(param_1, param_2, param_3) * rad;
                float2 param_4 = clamp(sc.xy + (of * uvS.xy), 0.001000000047497451305389404296875f.xx, 0.999000012874603271484375f.xx);
                float d = b45CsmD1(param_4);
                acc += step(sc.z - (tx * 1.5f), d);
            }
            float ins = (((step(0.0f, sc.x) * step(sc.x, 1.0f)) * step(0.0f, sc.y)) * step(sc.y, 1.0f)) * step(sc.z, 1.0f);
            c = lerp(1.0f, acc / 12.0f, ins);
            sh = lerp(c, sh, smoothstep(uCsmData1.z, uCsmData1.y, viewDepth));
        }
        bool _398 = viewDepth >= uCsmData0.x;
        bool _405;
        if (_398)
        {
            _405 = viewDepth < uCsmData0.y;
        }
        else
        {
            _405 = _398;
        }
        if (_405)
        {
            float4 sc_1 = mul(float4(sp, 1.0f), uCsmMat0);
            float c_1 = 1.0f;
            float3 r0_1 = float3(uCsmMat0[0].x, uCsmMat0[1].x, uCsmMat0[2].x);
            float3 r1_1 = float3(uCsmMat0[0].y, uCsmMat0[1].y, uCsmMat0[2].y);
            float3 r2_1 = float3(uCsmMat0[0].z, uCsmMat0[1].z, uCsmMat0[2].z);
            float3 uvS_1 = float3(max(length(r0_1), 9.9999999747524270787835121154785e-07f), max(length(r1_1), 9.9999999747524270787835121154785e-07f), max(length(r2_1), 9.9999999747524270787835121154785e-07f));
            float2 param_5 = gl_FragCoord.xy;
            float turn_1 = b45CsmIgn(param_5) * 6.283185482025146484375f;
            float tx_1 = 1.0f / (uvS_1.x * 2048.0f);
            float rad_1 = tx_1 * 3.0f;
            float acc_1 = 0.0f;
            for (int k_1 = 0; k_1 < 12; k_1++)
            {
                float param_6 = float(k_1);
                float param_7 = 12.0f;
                float param_8 = turn_1;
                float2 of_1 = b45CsmVogel(param_6, param_7, param_8) * rad_1;
                float2 param_9 = clamp(sc_1.xy + (of_1 * uvS_1.xy), 0.001000000047497451305389404296875f.xx, 0.999000012874603271484375f.xx);
                float d_1 = b45CsmD0(param_9);
                acc_1 += step(sc_1.z - (tx_1 * 1.5f), d_1);
            }
            float ins_1 = (((step(0.0f, sc_1.x) * step(sc_1.x, 1.0f)) * step(0.0f, sc_1.y)) * step(sc_1.y, 1.0f)) * step(sc_1.z, 1.0f);
            c_1 = lerp(1.0f, acc_1 / 12.0f, ins_1);
            sh = lerp(c_1, sh, smoothstep(uCsmData0.z, uCsmData0.y, viewDepth));
        }
        sh = lerp(1.0f, sh, uCsmMisc.y);
    }
    float h = uShadeTex.SampleLevel(_uShadeTex_sampler, (sp.xz - uShadeMapRect.xy) / uShadeMapRect.zw, 0.0f).x;
    float lit = smoothstep(h - 1.5f, h + 1.5f, sp.y + 3.0f);
    float distLit = lerp(1.0f, lit, smoothstep(uCsmData1.w * 0.85000002384185791015625f, uCsmData1.w, viewDepth));
    return sh * lerp(1.0f, distLit, step(0.5f, uCsmData0.w));
}

float3 b45GGX(float3 L, float3 V, float3 N, float3 f0, float rough)
{
    float nl = clamp(dot(N, L), 0.0f, 1.0f);
    float nv = clamp(dot(N, V), 9.9999997473787516355514526367188e-05f, 1.0f);
    float3 H = normalize(L + V);
    float nh = clamp(dot(N, H), 0.0f, 1.0f);
    float a = max(rough * rough, 0.00200000009499490261077880859375f);
    float a2 = a * a;
    float den = ((nh * nh) * (a2 - 1.0f)) + 1.0f;
    float D = a2 / (((3.1415927410125732421875f * den) * den) + 1.0000000116860974230803549289703e-07f);
    float k = ((rough + 1.0f) * (rough + 1.0f)) * 0.125f;
    float G = (nl / (((nl * (1.0f - k)) + k) + 9.9999997473787516355514526367188e-06f)) * (nv / (((nv * (1.0f - k)) + k) + 9.9999997473787516355514526367188e-06f));
    return (f0 * ((D * G) / ((4.0f * nv) * max(nl, 9.9999997473787516355514526367188e-05f)))) * nl;
}

float3 b45TreeEnvIrr(float3 dir)
{
    float3 d = normalize(dir);
    float ang = atan2(d.z, d.x + 9.999999717180685365747194737196e-10f);
    float u = (ang * 0.15915493667125701904296875f) + 0.5f;
    float t = acos(clamp(d.y, -1.0f, 1.0f)) * 0.3183098733425140380859375f;
    float fx = (u * 256.0f) - 0.5f;
    float fyc = clamp((t * 128.0f) - 0.5f, 0.0f, 127.0f);
    float x0f = floor(fx);
    float tx = fx - x0f;
    int wx0 = int(mod(mod(x0f, 256.0f) + 256.0f, 256.0f));
    int wx1 = int(mod(mod(x0f + 1.0f, 256.0f) + 256.0f, 256.0f));
    int y0 = int(floor(fyc));
    int y1 = min((y0 + 1), 127);
    float ty = fyc - floor(fyc);
    int col = 3;
    int row = 3;
    float3 c00 = uTreeEnvA.Load(int3(int2((col * 256) + wx0, (row * 128) + y0), 0)).xyz;
    float3 c10 = uTreeEnvA.Load(int3(int2((col * 256) + wx1, (row * 128) + y0), 0)).xyz;
    float3 c01 = uTreeEnvA.Load(int3(int2((col * 256) + wx0, (row * 128) + y1), 0)).xyz;
    float3 c11 = uTreeEnvA.Load(int3(int2((col * 256) + wx1, (row * 128) + y1), 0)).xyz;
    float3 a = lerp(lerp(c00, c10, tx.xxx), lerp(c01, c11, tx.xxx), ty.xxx);
    float x0f_1 = floor(fx);
    float tx_1 = fx - x0f_1;
    int wx0_1 = int(mod(mod(x0f_1, 256.0f) + 256.0f, 256.0f));
    int wx1_1 = int(mod(mod(x0f_1 + 1.0f, 256.0f) + 256.0f, 256.0f));
    int y0_1 = int(floor(fyc));
    int y1_1 = min((y0_1 + 1), 127);
    float ty_1 = fyc - floor(fyc);
    int col_1 = 3;
    int row_1 = 3;
    float3 c00_1 = uTreeEnvB.Load(int3(int2((col_1 * 256) + wx0_1, (row_1 * 128) + y0_1), 0)).xyz;
    float3 c10_1 = uTreeEnvB.Load(int3(int2((col_1 * 256) + wx1_1, (row_1 * 128) + y0_1), 0)).xyz;
    float3 c01_1 = uTreeEnvB.Load(int3(int2((col_1 * 256) + wx0_1, (row_1 * 128) + y1_1), 0)).xyz;
    float3 c11_1 = uTreeEnvB.Load(int3(int2((col_1 * 256) + wx1_1, (row_1 * 128) + y1_1), 0)).xyz;
    float3 b = lerp(lerp(c00_1, c10_1, tx_1.xxx), lerp(c01_1, c11_1, tx_1.xxx), ty_1.xxx);
    return lerp(a, b, clamp(uTreeEnvBlend, 0.0f, 1.0f).xxx);
}

float3 b45TreeLight(float3 albedo, float3 Nw, float3 NcrownW, float3 wp, float viewDepth, float rough, float ao, float selfLightMul, float translStrength, float brightness, float isLeaf, float3 tint)
{
    float3 Vw = normalize(uTreeViewPos - wp);
    float3 Lw = normalize(uTreeSunDir);
    float dotNL = clamp(dot(Nw, Lw), 0.0f, 1.0f);
    float sh = 1.0f;
    bool _1022 = uCsmMisc.x > 0.5f;
    bool _1029;
    if (!_1022)
    {
        _1029 = uCsmData0.w > 0.5f;
    }
    else
    {
        _1029 = _1022;
    }
    if (_1029)
    {
        float3 param = wp + (normalize(NcrownW) * (isLeaf * 0.3499999940395355224609375f));
        float3 param_1 = Nw;
        float param_2 = viewDepth;
        sh = nycSunCsmFactor(param, param_1, param_2);
    }
    float3 lightCol = (uTreeLightColor * sh) * selfLightMul;
    float3 scatter = normalize(Lw + (Nw * 0.300000011920928955078125f));
    float through = pow(clamp(dot(Vw, -scatter), 0.0f, 1.0f), 3.0f);
    float3 trans = ((((tint * float3(1.0f, 1.2000000476837158203125f, 0.449999988079071044921875f)) * (brightness * 1.5f)) * ((ao * 0.800000011920928955078125f) + 0.20000000298023223876953125f)) * isLeaf) * translStrength;
    float3 directDiffuse = ((lightCol * trans) * through) + ((lightCol * dotNL) * (albedo / 3.1415927410125732421875f.xxx));
    float3 param_3 = Lw;
    float3 param_4 = Vw;
    float3 param_5 = Nw;
    float3 param_6 = 0.039999999105930328369140625f.xxx;
    float param_7 = rough;
    float3 spec = lightCol * b45GGX(param_3, param_4, param_5, param_6, param_7);
    float hemiW = clamp((Nw.y * 0.5f) + 0.5f, 0.0f, 1.0f);
    float3 hemiIrr = lerp(uTreeHemiGround, uTreeHemiSky, hemiW.xxx);
    float3 param_8 = Nw;
    float3 envIrr = ((b45TreeEnvIrr(param_8) * 3.1415927410125732421875f) * uTreeEnvIntensity) * uTreeEnvOn;
    float3 indirect = ((hemiIrr + envIrr) * (albedo / 3.1415927410125732421875f.xxx)) * ao;
    return max((directDiffuse + spec) + indirect, 0.0f.xxx);
}

void fs_main_inner()
{
    float r0 = floor(vView.z);
    float between = frac(vView.z);
    float2 texel = 0.5f.xx / uPictureSize;
    float param = floor(vView.z);
    float perMetre = uPictureSize.y / (hComp(param) * 2.0f);
    float2 dx = float2(ddx(vAcross) * uPictureSize.x, ddx(vView.w) * perMetre);
    float2 dy = float2(ddy(vAcross) * uPictureSize.x, ddy(vView.w) * perMetre);
    float level = max(log2(max(max(dot(dx, dx), dot(dy, dy)), 9.9999999747524270787835121154785e-07f)) * 0.5f, 0.0f);
    float view0 = floor(vView.x + 0.5f);
    float view1 = mod(view0 + 1.0f, 12.0f);
    float rr0 = r0;
    float rr1 = min(r0 + 1.0f, 3.0f);
    float param_1 = rr0;
    float halfR0 = hComp(param_1);
    float param_2 = rr0;
    float footR0 = fComp(param_2);
    float param_3 = rr1;
    float halfR1 = hComp(param_3);
    float param_4 = rr1;
    float footR1 = fComp(param_4);
    float2 at0 = float2(vAcross, 0.5f - ((vView.w - footR0) / (halfR0 * 2.0f)));
    float2 at1 = float2(vAcross, 0.5f - ((vView.w - footR1) / (halfR1 * 2.0f)));
    float in0 = step(0.0f, at0.y) * step(at0.y, 1.0f);
    float in1 = step(0.0f, at1.y) * step(at1.y, 1.0f);
    float4 a00 = uAlb.SampleLevel(_uAlb_sampler, (float2(view0, rr0) + clamp(at0, texel, 1.0f.xx - texel)) / float2(12.0f, 4.0f), level);
    float4 a01 = uAlb.SampleLevel(_uAlb_sampler, (float2(view1, rr0) + clamp(at0, texel, 1.0f.xx - texel)) / float2(12.0f, 4.0f), level);
    float4 a10 = uAlb.SampleLevel(_uAlb_sampler, (float2(view0, rr1) + clamp(at1, texel, 1.0f.xx - texel)) / float2(12.0f, 4.0f), level);
    float4 a11 = uAlb.SampleLevel(_uAlb_sampler, (float2(view1, rr1) + clamp(at1, texel, 1.0f.xx - texel)) / float2(12.0f, 4.0f), level);
    float3 param_5 = a00.xyz;
    float3 _1447 = b45srgbToLinear(param_5);
    a00.x = _1447.x;
    a00.y = _1447.y;
    a00.z = _1447.z;
    float3 param_6 = a01.xyz;
    float3 _1457 = b45srgbToLinear(param_6);
    a01.x = _1457.x;
    a01.y = _1457.y;
    a01.z = _1457.z;
    float3 param_7 = a10.xyz;
    float3 _1467 = b45srgbToLinear(param_7);
    a10.x = _1467.x;
    a10.y = _1467.y;
    a10.z = _1467.z;
    float3 param_8 = a11.xyz;
    float3 _1477 = b45srgbToLinear(param_8);
    a11.x = _1477.x;
    a11.y = _1477.y;
    a11.z = _1477.z;
    float share0 = 1.0f - between;
    float share1 = between * step(0.0199999995529651641845703125f, between);
    float2 w0 = float2(a00.w * (1.0f - vView.y), a01.w * vView.y) * (in0 * share0);
    float2 w1 = float2(a10.w * (1.0f - vView.y), a11.w * vView.y) * (in1 * share1);
    float4 sum = float4((((a00.xyz * w0.x) + (a01.xyz * w0.y)) + (a10.xyz * w1.x)) + (a11.xyz * w1.y), ((w0.x + w0.y) + w1.x) + w1.y);
    float solid = ((max(a00.w, a01.w) * in0) * share0) + ((max(a10.w, a11.w) * in1) * share1);
    float4 albedo = float4(sum.xyz / max(sum.w, 9.9999997473787516355514526367188e-05f).xxx, lerp(sum.w, solid, 0.25f));
    float2 param_9 = float2((vAcross * uHalfWidth) * 2.0f, vView.w) * 3.0f;
    float param_10 = 0.100000001490116119384765625f;
    float param_11 = 0.89999997615814208984375f;
    float param_12 = b45Noise2(uNoise, _uNoise_sampler, param_9);
    float piece = b45SStep(param_10, param_11, param_12) * 0.699999988079071044921875f;
    float param_13 = piece;
    float param_14 = piece + 0.300000011920928955078125f;
    float param_15 = vShown;
    float shownMix = b45SStep(param_13, param_14, param_15);
    float shown = (vShown < 1.0f) ? shownMix : 1.0f;
    float alpha = albedo.w * shown;
    float rrN = floor(vView.z + 0.5f);
    float param_16 = rrN;
    float halfRN = hComp(param_16);
    float param_17 = rrN;
    float footRN = fComp(param_17);
    float2 atN = float2(vAcross, 0.5f - ((vView.w - footRN) / (halfRN * 2.0f)));
    float4 sA = uSurf.SampleLevel(_uSurf_sampler, (float2(view0, rrN) + clamp(atN, texel, 1.0f.xx - texel)) / float2(12.0f, 4.0f), level);
    float4 sB = uSurf.SampleLevel(_uSurf_sampler, (float2(view1, rrN) + clamp(atN, texel, 1.0f.xx - texel)) / float2(12.0f, 4.0f), level);
    float4 _1702;
    if (albedo.w > 0.4000000059604644775390625f)
    {
        _1702 = lerp(sA, sB, vView.y.xxxx);
    }
    else
    {
        _1702 = 0.5f.xxxx;
    }
    float4 surf = _1702;
    float param_18 = 0.100000001490116119384765625f;
    float param_19 = 0.300000011920928955078125f;
    float param_20 = surf.w;
    float isLeaf = b45SStep(param_18, param_19, param_20);
    float crownAO = lerp(0.60000002384185791015625f, clamp((surf.w - 0.300000011920928955078125f) / 0.699999988079071044921875f, 0.0f, 1.0f), isLeaf);
    float3 alb = albedo.xyz * lerp(1.0f.xxx, vData.xyz * 2.0f, isLeaf.xxx);
    float rough = lerp(0.930000007152557373046875f, 0.64999997615814208984375f, isLeaf);
    float3 param_21 = ((surf.xyz * 2.0f) - 1.0f.xxx) / vImpScale;
    float param_22 = vImpYaw;
    float3 Nw = normalize(b45TurnYaw(param_21, param_22));
    float ao = (crownAO * 0.75f) + 0.25f;
    float param_23 = 0.0f;
    float param_24 = 0.800000011920928955078125f;
    float param_25 = crownAO;
    float selfSh = (b45SStep(param_23, param_24, param_25) * 0.64999997615814208984375f) + 0.07999999821186065673828125f;
    float param_26 = 0.300000011920928955078125f;
    float param_27 = -0.800000011920928955078125f;
    float param_28 = dot(normalize(uTreeViewPos - vWorld), normalize(uTreeSunDir));
    float farSide = b45SStep(param_26, param_27, param_28);
    float exactLightColMul = selfSh * (1.0f - (0.60000002384185791015625f * farSide));
    float3 param_29 = alb;
    float3 param_30 = Nw;
    float3 param_31 = Nw;
    float3 param_32 = vWorld;
    float param_33 = vViewDepth;
    float param_34 = rough;
    float param_35 = ao;
    float param_36 = exactLightColMul;
    float param_37 = 1.0f;
    float param_38 = 0.60000002384185791015625f;
    float param_39 = isLeaf;
    float3 param_40 = vData.xyz;
    float3 c = b45TreeLight(param_29, param_30, param_31, param_32, param_33, param_34, param_35, param_36, param_37, param_38, param_39, param_40);
    if ((alpha < 0.5f) || (uLinearForwardOut < (-1.0f)))
    {
        discard;
    }
    float4 _1837;
    if (uShadowPass > 0.5f)
    {
        _1837 = float4(vShadowNdcZ, 0.0f, 0.0f, 1.0f);
    }
    else
    {
        _1837 = float4(c, 1.0f);
    }
    fragColor = _1837;
}

SPIRV_Cross_Output fs_main(SPIRV_Cross_Input stage_input)
{
    gl_FragCoord = stage_input.gl_FragCoord;
    gl_FragCoord.w = 1.0 / gl_FragCoord.w;
    vView = stage_input.vView;
    vAcross = stage_input.vAcross;
    vShown = stage_input.vShown;
    vData = stage_input.vData;
    vImpScale = stage_input.vImpScale;
    vImpYaw = stage_input.vImpYaw;
    vWorld = stage_input.vWorld;
    vViewDepth = stage_input.vViewDepth;
    vShadowNdcZ = stage_input.vShadowNdcZ;
    fs_main_inner();
    SPIRV_Cross_Output stage_output;
    stage_output.fragColor = fragColor;
    return stage_output;
}
