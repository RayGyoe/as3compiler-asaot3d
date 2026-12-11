// EndShaders -- every GLSL ES 3.00 program for "The End of Time" (M37).
//
// Ported from the reference single-file three.js demo (temp/index.html,
// "时间的尽头 · THE END OF TIME"): a black hole devouring time itself -- a
// broken gold clock ring, Keplerian sand-of-time particles, a frozen second
// hand, relativistic jets, and an HDR bloom finale. The reference shaders are
// GLSL ES 1.00 (attribute/varying/gl_FragColor/texture2D); this channel is
// ES 3.00 only (in/out, texture(), an explicit out vec4), so every program is
// rewritten, not copied. See native-shader.md §4.1.
//
// TWO ENGINE CONSTRAINTS SHAPE THE PARTICLE SHADERS:
//   * The native channel binds only position/normal/uv/color (ALIASES in
//     NativeShaderRenderer). The reference's custom `aSeed` attribute would
//     read zeros, so each particle's vec4 seed is packed into the standard
//     streams: position.xyz = seed.xyz, uv.x = seed.w, uv.y = corner id (0..3).
//   * Stage3D has no point primitives / gl_PointSize. Each particle is a
//     camera-facing quad expanded in VIEW space (mv.xy += corner * halfWorld),
//     which billboards without any camera-basis uniform. uPointScale converts
//     the reference's pixel size into a world half-size at the vertex depth.
//
// Additive passes output PREMULTIPLIED rgb (col * alpha) because the demo
// blends with setBlendFactors("one","one") -- three.js AdditiveBlending is
// (srcAlpha, one), so the alpha must already be folded into the colour.
package
{
    public class EndShaders
    {
        // ---- shared noise (reference NOISE chunk, ES 3.00) ----------------
        public static const NOISE:String =
            "float hash13(vec3 p){ p=fract(p*0.1031); p+=dot(p,p.zyx+31.32); return fract((p.x+p.y)*p.z); }\n" +
            "float vnoise(vec3 p){ vec3 i=floor(p), f=fract(p); f=f*f*(3.0-2.0*f);\n" +
            "  return mix(mix(mix(hash13(i),hash13(i+vec3(1,0,0)),f.x),mix(hash13(i+vec3(0,1,0)),hash13(i+vec3(1,1,0)),f.x),f.y),\n" +
            "             mix(mix(hash13(i+vec3(0,0,1)),hash13(i+vec3(1,0,1)),f.x),mix(hash13(i+vec3(0,1,1)),hash13(i+vec3(1,1,1)),f.x),f.y),f.z); }\n" +
            "float fbm(vec3 p){ float s=0.0,a=0.5; for(int i=0;i<4;i++){ s+=a*vnoise(p); p=p*2.03+vec3(11.7); a*=0.5; } return s; }\n";

        // ---- fullscreen quad (post / probe) -------------------------------
        public static const QUAD_VS:String =
            "#version 300 es\n" +
            "in vec3 aPos;\n" +
            "in vec2 aUV;\n" +
            "out vec2 vUV;\n" +
            "void main(){ vUV=aUV; gl_Position=vec4(aPos.xy,0.0,1.0); }\n";

        // ---- world-space vertex (hole / disk / jets / halo / relic / hand /
        //      numerals / background). No normalMatrix uniform exists on this
        //      channel, so normals go through mat3(modelMatrix); the merged
        //      tick/shard meshes bake WORLD normals and run with identity model.
        public static const WORLD_VS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec3 aPos;\n" +
            "in vec3 aNormal;\n" +
            "in vec2 aUV;\n" +
            "uniform mat4 modelMatrix;\n" +
            "uniform mat4 viewMatrix;\n" +
            "uniform mat4 projectionMatrix;\n" +
            "out vec3 vN;\n" +
            "out vec3 vWp;\n" +
            "out vec2 vUV;\n" +
            "void main(){\n" +
            "  vec4 wp = modelMatrix * vec4(aPos,1.0);\n" +
            "  vWp = wp.xyz;\n" +
            "  vN = normalize(mat3(modelMatrix) * aNormal);\n" +
            "  vUV = aUV;\n" +
            "  gl_Position = projectionMatrix * viewMatrix * wp;\n" +
            "}\n";

        // ---- deep-space background (nebula + two twinkling star layers) ----
        public static const BG_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "uniform float uTime;\n" +
            "in vec3 vWp;\n" +
            "out vec4 fragColor;\n" +
            NOISE +
            "void main(){\n" +
            "  vec3 dir = normalize(vWp);\n" +
            "  float n1 = fbm(dir*2.6 + vec3(0.0,uTime*0.004,0.0));\n" +
            "  float n2 = fbm(dir*5.0 + vec3(7.3) - vec3(uTime*0.003,0.0,0.0));\n" +
            "  vec3 col = mix(vec3(0.008,0.010,0.028), vec3(0.030,0.045,0.110), smoothstep(0.35,0.85,n1));\n" +
            "  col += vec3(0.10,0.05,0.16)*smoothstep(0.55,0.95,n2)*0.55;\n" +
            "  col += vec3(0.02,0.09,0.13)*smoothstep(0.60,0.95,n1*n2*2.2)*0.6;\n" +
            "  float band = exp(-pow(dot(dir,normalize(vec3(0.35,1.0,0.2)))*2.6,2.0));\n" +
            "  col += vec3(0.05,0.05,0.09)*band*(0.4+0.6*n2);\n" +
            "  for(int L=0;L<2;L++){\n" +
            "    float sc = (L==0)?90.0:160.0;\n" +
            "    vec3 sp = dir*sc;\n" +
            "    vec3 id = floor(sp);\n" +
            "    vec3 f = fract(sp)-0.5;\n" +
            "    float h = hash13(id+float(L)*17.0);\n" +
            "    if(h>0.80){\n" +
            "      vec3 off = vec3(hash13(id+1.7),hash13(id+3.1),hash13(id+5.3))-0.5;\n" +
            "      float d = length(f-off*0.7);\n" +
            "      float tw = 0.55+0.45*sin(uTime*(0.6+h*2.5)+h*40.0);\n" +
            "      float star = smoothstep(0.10,0.0,d)*tw;\n" +
            "      vec3 tint = mix(vec3(0.75,0.85,1.0),vec3(1.0,0.85,0.65),hash13(id+9.2));\n" +
            "      col += tint*star*((L==0)?0.9:0.45)*(0.35+0.65*hash13(id+4.4));\n" +
            "    }\n" +
            "  }\n" +
            "  fragColor = vec4(col,1.0);\n" +
            "}\n";

        // ---- event horizon (pure black + breathing fresnel rim) -----------
        public static const HOLE_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "uniform float uTime;\n" +
            "uniform float uCollapse;\n" +
            "uniform vec3 cameraPosition;\n" +
            "in vec3 vN;\n" +
            "in vec3 vWp;\n" +
            "out vec4 fragColor;\n" +
            "void main(){\n" +
            "  vec3 n = normalize(vN);\n" +
            "  vec3 v = normalize(cameraPosition - vWp);\n" +
            "  float fres = pow(1.0-abs(dot(n,v)),3.0);\n" +
            "  vec3 rim = mix(vec3(1.0,0.62,0.25),vec3(0.55,0.75,1.0),0.5+0.5*sin(uTime*0.4));\n" +
            "  float glow = fres*(0.55+0.2*sin(uTime*1.7))*(1.0+uCollapse*2.5);\n" +
            "  fragColor = vec4(rim*glow*0.5,1.0);\n" +
            "}\n";

        // ---- photon ring (camera-facing billboard, additive) --------------
        // ringR tuned so the bright ring hugs just outside the r=5 horizon
        // (plane 24 wide -> ringR*12 world radius); drawn with depth test off
        // so it reads as a ring around the black disc, not hidden inside it.
        public static const HALO_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "uniform float uTime;\n" +
            "uniform float uCollapse;\n" +
            "in vec2 vUV;\n" +
            "out vec4 fragColor;\n" +
            "void main(){\n" +
            "  vec2 p = vUV*2.0-1.0;\n" +
            "  float r = length(p);\n" +
            "  float ang = atan(p.y,p.x);\n" +
            "  float ringR = 0.44;\n" +
            "  float flick = 0.9+0.1*sin(uTime*2.3)+0.05*sin(uTime*5.1+ang*3.0);\n" +
            "  float ring = exp(-pow((r-ringR)/0.022,2.0));\n" +
            "  float asym = 0.72+0.5*sin(ang+uTime*0.5);\n" +
            "  float glow = exp(-pow((r-ringR)/0.14,2.0))*0.30;\n" +
            "  float outer = exp(-pow((r-0.50)/0.34,2.0))*0.10;\n" +
            "  float i = (ring*1.6*asym+glow+outer)*flick*(1.0+uCollapse*2.2);\n" +
            "  vec3 col = mix(vec3(1.0,0.72,0.34),vec3(1.0,0.95,0.85),ring);\n" +
            "  fragColor = vec4(col*i,1.0);\n" +
            "}\n";

        // ---- accretion disk (Keplerian shear + doppler beaming) -----------
        public static const DISK_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "uniform float uTime;\n" +
            "uniform float uCollapse;\n" +
            "in vec3 vWp;\n" +
            "out vec4 fragColor;\n" +
            NOISE +
            "void main(){\n" +
            "  float r = length(vWp.xz);\n" +
            "  float ang = atan(vWp.z,vWp.x);\n" +
            "  float inner = 5.4, outer = 24.0;\n" +
            "  float t = clamp((r-inner)/(outer-inner),0.0,1.0);\n" +
            "  float speed = 14.0/pow(r,1.5);\n" +
            "  float a2 = ang - uTime*speed*(1.0+uCollapse*2.0);\n" +
            "  vec2 np = vec2(cos(a2),sin(a2))*r;\n" +
            "  float n = fbm(vec3(np*0.55, r*0.35 - uTime*0.10));\n" +
            "  float n2 = fbm(vec3(np*1.6 + 7.3, r*0.8));\n" +
            "  float streaks = smoothstep(0.32,0.85,n*0.65+n2*0.5);\n" +
            "  float radial = pow(1.0-t,1.7);\n" +
            "  float edge = smoothstep(0.0,0.06,t)*(1.0-smoothstep(0.72,1.0,t));\n" +
            "  float doppler = 0.55+0.85*(0.5+0.5*sin(ang+1.2));\n" +
            "  float heat = pow(1.0-t,2.2);\n" +
            "  vec3 col = mix(vec3(0.45,0.12,0.03),vec3(1.0,0.45,0.12),smoothstep(0.0,0.45,heat));\n" +
            "  col = mix(col,vec3(1.0,0.85,0.55),smoothstep(0.45,0.85,heat));\n" +
            "  col = mix(col,vec3(1.0,0.98,0.92),smoothstep(0.85,1.0,heat));\n" +
            "  float i = radial*edge*(0.35+streaks*1.5)*doppler*(1.0+uCollapse*2.5);\n" +
            "  i += exp(-pow((r-inner*1.12)/0.9,2.0))*1.4*(0.7+0.3*sin(uTime*2.0+ang*3.0));\n" +
            "  fragColor = vec4(col*i,1.0);\n" +
            "}\n";

        // ---- relativistic jets (blue-white cone shells) -------------------
        public static const JET_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "uniform float uTime;\n" +
            "uniform float uCollapse;\n" +
            "uniform float uDir;\n" +
            "uniform vec3 cameraPosition;\n" +
            "in vec2 vUV;\n" +
            "in vec3 vN;\n" +
            "in vec3 vWp;\n" +
            "out vec4 fragColor;\n" +
            NOISE +
            "void main(){\n" +
            "  float h = vUV.y;\n" +
            "  float flow = fbm(vec3(vUV.x*6.0, h*4.0 - uTime*1.6*uDir, uTime*0.2));\n" +
            "  float body = smoothstep(0.0,0.12,h)*(1.0-smoothstep(0.55,1.0,h));\n" +
            "  float shell = pow(1.0-abs(dot(normalize(vN),normalize(cameraPosition-vWp))),1.5);\n" +
            "  float i = body*(0.25+flow*0.9)*(0.35+shell*1.1)*(1.0+uCollapse*3.0);\n" +
            "  vec3 col = mix(vec3(0.35,0.6,1.0),vec3(0.8,0.95,1.0),flow);\n" +
            "  fragColor = vec4(col*i*0.55,1.0);\n" +
            "}\n";

        // ---- sand of time: 30k Keplerian billboards -----------------------
        public static const SAND_VS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec3 aPos;\n" +
            "in vec2 aUV;\n" +
            "uniform mat4 viewMatrix;\n" +
            "uniform mat4 projectionMatrix;\n" +
            "uniform float uTime;\n" +
            "uniform float uCollapse;\n" +
            "uniform float uDpr;\n" +
            "uniform float uPointScale;\n" +
            "uniform vec3 uMouse;\n" +
            "uniform float uMouseActive;\n" +
            "uniform vec4 uRipple;\n" +
            "out vec3 vColor;\n" +
            "out float vAlpha;\n" +
            "out vec2 vQuad;\n" +
            "void main(){\n" +
            "  vec4 aSeed = vec4(aPos, aUV.x);\n" +
            "  float corner = aUV.y;\n" +
            "  float r0 = 8.0 + pow(aSeed.x,1.6)*58.0;\n" +
            "  float incl = (aSeed.y-0.5)*0.22;\n" +
            "  float phase = aSeed.z*6.2831853;\n" +
            "  float lifeSpeed = (0.010+0.020*aSeed.w)*(0.35+0.65*pow(20.0/r0,1.5));\n" +
            "  float prog = fract(aSeed.z*7.13 + uTime*lifeSpeed*(1.0+uCollapse*3.0));\n" +
            "  float r = mix(r0, 5.6, pow(prog,1.7));\n" +
            "  r = mix(r, 5.2, uCollapse*0.85);\n" +
            "  float ang = phase + uTime*(9.0/pow(r,1.5))*(1.0+uCollapse*4.0) + prog*2.0;\n" +
            "  float y = incl*r*0.35 + sin(ang*2.0+aSeed.x*20.0)*0.4;\n" +
            "  vec3 pos = vec3(cos(ang)*r, y, sin(ang)*r);\n" +
            "  vec3 dm = pos - uMouse;\n" +
            "  float dist = length(dm);\n" +
            "  float force = uMouseActive*smoothstep(16.0,0.0,dist);\n" +
            "  pos += normalize(dm+vec3(0.001))*force*6.0;\n" +
            "  pos.y += force*3.0;\n" +
            "  float rt = uTime - uRipple.z;\n" +
            "  if(uRipple.w>0.5 && rt>0.0 && rt<3.0){\n" +
            "    float rd = distance(pos.xz, uRipple.xy);\n" +
            "    float wave = exp(-pow((rd-rt*22.0)/3.5,2.0))*(1.0-rt/3.0);\n" +
            "    pos.y += wave*4.0;\n" +
            "    pos.xz += normalize(pos.xz-uRipple.xy+vec2(0.001))*wave*2.5;\n" +
            "  }\n" +
            "  float glow = force*1.5;\n" +
            "  float heat = clamp(pow(6.0/r,1.6),0.0,1.0);\n" +
            "  vec3 cold = vec3(0.20,0.40,0.86);\n" +
            "  vec3 warm = vec3(1.00,0.62,0.25);\n" +
            "  vec3 hot  = vec3(1.00,0.93,0.80);\n" +
            "  vColor = mix(cold,warm,smoothstep(0.05,0.5,heat));\n" +
            "  vColor = mix(vColor,hot,smoothstep(0.5,1.0,heat));\n" +
            "  vColor += glow*vec3(1.0,0.9,0.7);\n" +
            "  vColor *= 1.0+uCollapse*1.2;\n" +
            "  float fade = smoothstep(0.0,0.05,prog)*(1.0-smoothstep(0.90,1.0,prog));\n" +
            "  vAlpha = fade*(0.35+0.65*aSeed.x)*(0.8+glow)*mix(0.14,1.0,smoothstep(0.0,0.45,heat));\n" +
            "  vec4 mv = viewMatrix * vec4(pos,1.0);\n" +
            "  float pixelSize = mix(0.9,2.4,aSeed.w)*(0.65+0.55*heat)*(1.0+glow*0.8)*uDpr;\n" +
            "  pixelSize = clamp(pixelSize*(160.0/-mv.z),0.75,24.0);\n" +
            "  float halfWorld = pixelSize*(-mv.z)*uPointScale*0.5;\n" +
            "  vec2 c = corner<0.5?vec2(-1,-1):(corner<1.5?vec2(1,-1):(corner<2.5?vec2(1,1):vec2(-1,1)));\n" +
            "  mv.xy += c*halfWorld;\n" +
            "  vQuad = c*0.5+0.5;\n" +
            "  gl_Position = projectionMatrix * mv;\n" +
            "}\n";

        public static const SAND_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec3 vColor;\n" +
            "in float vAlpha;\n" +
            "in vec2 vQuad;\n" +
            "out vec4 fragColor;\n" +
            "void main(){\n" +
            "  vec2 q = vQuad-0.5;\n" +
            "  float d = length(q);\n" +
            "  if(d>0.5) discard;\n" +
            "  float a = smoothstep(0.5,0.06,d);\n" +
            "  float core = smoothstep(0.16,0.0,d);\n" +
            "  vec3 col = vColor*(a*0.55+core*1.5);\n" +
            "  fragColor = vec4(col*vAlpha*a,1.0);\n" +
            "}\n";

        // ---- foreground dust (depth layer) --------------------------------
        public static const DUST_VS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec3 aPos;\n" +
            "in vec2 aUV;\n" +
            "uniform mat4 viewMatrix;\n" +
            "uniform mat4 projectionMatrix;\n" +
            "uniform float uTime;\n" +
            "uniform float uDpr;\n" +
            "uniform float uPointScale;\n" +
            "out float vA;\n" +
            "out vec2 vQuad;\n" +
            "void main(){\n" +
            "  float aSeed = aUV.x;\n" +
            "  float corner = aUV.y;\n" +
            "  vec3 p = aPos;\n" +
            "  p.x += sin(uTime*0.05+aSeed*40.0)*2.5;\n" +
            "  p.y += cos(uTime*0.04+aSeed*60.0)*1.8;\n" +
            "  p.z += sin(uTime*0.06+aSeed*80.0)*2.5;\n" +
            "  vec4 mv = viewMatrix*vec4(p,1.0);\n" +
            "  vA = 0.10+0.12*aSeed;\n" +
            "  float pixelSize = clamp((1.0+aSeed*1.6)*uDpr*(120.0/-mv.z),0.5,8.0);\n" +
            "  float halfWorld = pixelSize*(-mv.z)*uPointScale*0.5;\n" +
            "  vec2 c = corner<0.5?vec2(-1,-1):(corner<1.5?vec2(1,-1):(corner<2.5?vec2(1,1):vec2(-1,1)));\n" +
            "  mv.xy += c*halfWorld;\n" +
            "  vQuad = c*0.5+0.5;\n" +
            "  gl_Position = projectionMatrix*mv;\n" +
            "}\n";

        public static const DUST_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in float vA;\n" +
            "in vec2 vQuad;\n" +
            "out vec4 fragColor;\n" +
            "void main(){\n" +
            "  float d = length(vQuad-0.5);\n" +
            "  if(d>0.5) discard;\n" +
            "  float a = smoothstep(0.5,0.0,d);\n" +
            "  fragColor = vec4(vec3(1.0,0.9,0.72)*a*0.6*vA,1.0);\n" +
            "}\n";

        // ---- gold relic (clock arcs / ticks / shards) ---------------------
        public static const RELIC_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "uniform float uTime;\n" +
            "uniform float uCollapse;\n" +
            "uniform float uBoost;\n" +
            "uniform vec3 cameraPosition;\n" +
            "in vec3 vN;\n" +
            "in vec3 vWp;\n" +
            "out vec4 fragColor;\n" +
            NOISE +
            "void main(){\n" +
            "  vec3 n = normalize(vN);\n" +
            "  vec3 v = normalize(cameraPosition-vWp);\n" +
            "  vec3 ldir = normalize(-vWp);\n" +
            "  float diff = max(dot(n,ldir),0.0);\n" +
            "  float spec = pow(max(dot(n,normalize(ldir+v)),0.0),42.0);\n" +
            "  float fres = pow(1.0-abs(dot(n,v)),2.5);\n" +
            "  float veins = smoothstep(0.60,0.78,fbm(vWp*0.8+vec3(0.0,uTime*0.05,0.0)));\n" +
            "  vec3 gold = vec3(1.0,0.72,0.32);\n" +
            "  vec3 col = vec3(0.045,0.032,0.020);\n" +
            "  col += gold*(diff*0.22+spec*1.4+fres*0.85)*uBoost;\n" +
            "  col += gold*veins*(0.35+uCollapse*2.2)*uBoost;\n" +
            "  col += vec3(1.0,0.9,0.7)*uCollapse*fres*1.5;\n" +
            "  fragColor = vec4(col,1.0);\n" +
            "}\n";

        // ---- frozen second hand (additive tapered blade) ------------------
        public static const HAND_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "uniform float uTime;\n" +
            "uniform float uCollapse;\n" +
            "in vec2 vUV;\n" +
            "out vec4 fragColor;\n" +
            "void main(){\n" +
            "  float body = smoothstep(0.0,0.10,vUV.y)*(1.0-smoothstep(0.86,1.0,vUV.y));\n" +
            "  float taper = 1.0-abs(vUV.x-0.5)*2.0;\n" +
            "  float core = pow(taper,3.0);\n" +
            "  vec3 col = mix(vec3(1.0,0.75,0.35),vec3(1.0,0.97,0.90),vUV.y);\n" +
            "  float i = body*(core*1.6+0.25*taper)*(1.15+uCollapse*3.0);\n" +
            "  i += body*smoothstep(0.72,1.0,vUV.y)*0.7*(0.5+0.5*sin(uTime*3.0));\n" +
            "  fragColor = vec4(col*i*0.9,1.0);\n" +
            "}\n";

        // ---- Roman numeral billboard (textured, additive) -----------------
        public static const NUMERAL_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "uniform sampler2D uMap;\n" +
            "uniform float uCollapse;\n" +
            "in vec2 vUV;\n" +
            "out vec4 fragColor;\n" +
            "void main(){\n" +
            "  vec4 t = texture(uMap,vec2(vUV.x,1.0-vUV.y));\n" +
            "  vec3 col = t.rgb*vec3(1.0,0.85,0.62)*(1.0+uCollapse*1.5);\n" +
            "  fragColor = vec4(col*t.a,1.0);\n" +
            "}\n";

        // ---- post: bright pass --------------------------------------------
        public static const BRIGHT_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "uniform sampler2D tInput;\n" +
            "uniform float uThresh;\n" +
            "in vec2 vUV;\n" +
            "out vec4 fragColor;\n" +
            "void main(){\n" +
            "  vec3 c = texture(tInput,vUV).rgb;\n" +
            "  float l = dot(c,vec3(0.2126,0.7152,0.0722));\n" +
            "  fragColor = vec4(c*smoothstep(uThresh,uThresh+0.7,l),1.0);\n" +
            "}\n";

        // ---- post: separable 5-tap gaussian -------------------------------
        public static const BLUR_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "uniform sampler2D tInput;\n" +
            "uniform vec2 uDir;\n" +
            "in vec2 vUV;\n" +
            "out vec4 fragColor;\n" +
            "void main(){\n" +
            "  vec3 s = texture(tInput,vUV).rgb*0.227027;\n" +
            "  s += (texture(tInput,vUV+uDir*1.3846).rgb+texture(tInput,vUV-uDir*1.3846).rgb)*0.3162162;\n" +
            "  s += (texture(tInput,vUV+uDir*3.2308).rgb+texture(tInput,vUV-uDir*3.2308).rgb)*0.0702703;\n" +
            "  fragColor = vec4(s,1.0);\n" +
            "}\n";

        // ---- post: composite (CA + bloom + flash + vignette + grain + ACES)
        public static const COMPOSITE_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "uniform sampler2D tScene;\n" +
            "uniform sampler2D tB0;\n" +
            "uniform sampler2D tB1;\n" +
            "uniform sampler2D tB2;\n" +
            "uniform sampler2D tB3;\n" +
            "uniform float uBloom;\n" +
            "uniform float uTime;\n" +
            "uniform float uFlash;\n" +
            "uniform float uFade;\n" +
            "uniform float uCA;\n" +
            "uniform float uExposure;\n" +
            "uniform vec2 uRes;\n" +
            "in vec2 vUV;\n" +
            "out vec4 fragColor;\n" +
            NOISE +
            "vec3 aces(vec3 x){ return clamp((x*(2.51*x+0.03))/(x*(2.43*x+0.59)+0.14),0.0,1.0); }\n" +
            "void main(){\n" +
            "  vec2 d = vUV-0.5;\n" +
            "  float r2 = dot(d,d);\n" +
            "  vec2 off = d*r2*uCA;\n" +
            "  vec3 scene;\n" +
            "  scene.r = texture(tScene,vUV+off).r;\n" +
            "  scene.g = texture(tScene,vUV).g;\n" +
            "  scene.b = texture(tScene,vUV-off).b;\n" +
            "  vec3 bloom = texture(tB0,vUV).rgb*0.50+texture(tB1,vUV).rgb*0.38\n" +
            "             + texture(tB2,vUV).rgb*0.28+texture(tB3,vUV).rgb*0.20;\n" +
            "  vec3 c = (scene+bloom*uBloom)*uExposure;\n" +
            "  c += uFlash*vec3(1.0,0.93,0.80)*3.5;\n" +
            "  c = aces(c);\n" +
            "  c *= 1.0-smoothstep(0.35,1.15,length(d)*1.6)*0.55;\n" +
            "  float g = hash13(vec3(vUV*uRes,fract(uTime)*60.0));\n" +
            "  c += (g-0.5)*0.026;\n" +
            "  c = max(c,vec3(0.0));\n" +
            "  c += vec3(0.004,0.005,0.012)*(1.0-smoothstep(0.0,0.25,dot(c,vec3(0.333))));\n" +
            "  c = pow(c,vec3(1.0/2.2));\n" +
            "  fragColor = vec4(c*uFade,1.0);\n" +
            "}\n";

        // ---- self-check probe: read one channel of a target to the back buffer
        public static const PROBE_FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "uniform sampler2D uSrc;\n" +
            "uniform int uChan;\n" +
            "uniform float uGain;\n" +
            "uniform float uBias;\n" +
            "in vec2 vUV;\n" +
            "out vec4 fragColor;\n" +
            "void main(){\n" +
            "  vec4 t = textureLod(uSrc,vUV,0.0);\n" +
            "  float v = uChan==0?t.r:(uChan==1?t.g:(uChan==2?t.b:t.a));\n" +
            "  float e = clamp(v*uGain+uBias,0.0,1.0);\n" +
            "  fragColor = vec4(e,e,e,1.0);\n" +
            "}\n";
    }
}