// Steam -- Con Edison orange/white steam stacks and their billowing plume.
//
// The reference (mrdoob/slop-newyork, js/street-details.js §3) plants a 2.85 m
// striped stack plus four NYCDOT sawhorse barricades in the parking lane near a
// handful of intersections, and above each stack 36 camera-facing puffs that
// rise, drift downwind and curl. The puffs are ONE instanced draw: the vertex
// stage owns the whole animation (world position, curl, billboard scale), so
// nothing is uploaded per frame except a single `uTime` float.
//
// The static parts (five bands, four barricades) are ordinary CityGeo buckets
// built by CityBuilder.buildSteam(); this class owns the plume mesh, its
// ShaderMaterial and the two per-frame inputs: uTime and the sky colours the
// vapour is tinted from.
//
// WHY A HAND-WRITTEN SHADER AND NOT THE LIT PATH. The plume is ~500 translucent
// billboards whose motion is a pure function of (per-instance attributes, time)
// -- exactly what an instanced vertex stage is for. One draw call, no vertex
// buffer ever rewritten. The vapour constants are authored as final pixels, so
// the fragment stage mixes in display space like the unlit pass and does not
// tone map (tone mapping it would lift grey vapour towards white).
package city
{
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.materials.Material;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.objects.Mesh;

    public class Steam
    {
        public static const PUFFS_PER_STACK:int = 36;
        // The stack's mouth: 2.75 m above the road, where the reference starts
        // its puffs (the top band ends at 2.8).
        public static const MOUTH_Y:Number = 2.75;
        // A stack sits this far SOUTH of the cross street's centreline (+z is
        // grid south), clear of the crosswalk and the crossing traffic.
        public static const STREET_OFFSET:Number = 18;
        // Stack centre as a fraction of the avenue's half-width: the parking
        // lane. Checked against Traffic's lane grid (LANE_INSET 0.78): for a
        // 4-lane 19.5 m avenue the outer lane edge + a car half-width is 6.63 m
        // and the stack's far side is 0.80 * 9.75 = 7.80 (radius 0.36), with the
        // barricade ending at 8.72 -- still inside the 9.75 m kerb.
        public static const SIDE_FRAC:Number = 0.80;

        // One row per stack: avenue name, cross street number, side of the avenue
        // (+1 east / -1 west), wind x, wind z. Same spirit as the reference's
        // steamLocations, re-placed on the fixture's real street grid (the
        // reference's x/z are in its own compressed frame and its avenue x is
        // not our centreline).
        private static const SITE_TABLE:Array = [
            ["5th Ave",                                 37,  1, -1.00, -0.18],
            ["5th Ave",                                 34, -1,  0.95, -0.22],
            ["5th Ave",                                 40,  1, -1.00,  0.15],
            ["5th Ave",                                 43, -1,  0.92, -0.20],
            ["5th Ave",                                 32,  1, -0.90, -0.22],
            ["5th Ave",                                 31, -1,  0.90,  0.18],
            ["6th Ave / Lenox Ave",                     37, -1,  0.95,  0.20],
            ["6th Ave / Lenox Ave",                     48,  1, -0.95, -0.18],
            ["7th Ave / Adam Clayton Powell Jr Blvd",   45,  1,  1.00, -0.15],
            ["Park Ave",                                46, -1,  0.92,  0.16],
            ["Lexington Ave",                           42,  1, -0.90, -0.16],
            ["Lexington Ave",                           51, -1,  0.90,  0.16],
            ["Madison Ave",                             45,  1, -0.88,  0.14],
            ["8th Ave / Central Park West",             42, -1,  0.90,  0.18]
        ];

        // The plume vertex stage: the reference's createSteamMaterial position
        // node, verbatim in world metres, then a view-space billboard offset.
        // Per-instance (divisor 1) streams:
        //   iOrigin = (x, y, z, phaseOffset)
        //   iWind   = (windX, riseSpeed, windZ, spinSpeed)
        //   iParams = (curlSeed, scaleMul, 0, 0)
        public static const VS:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "layout(location = 1) in vec4 iOrigin;\n" +
            "layout(location = 2) in vec4 iWind;\n" +
            "layout(location = 3) in vec4 iParams;\n" +
            "uniform mat4 viewMatrix;\n" +
            "uniform mat4 projectionMatrix;\n" +
            "uniform float uTime;\n" +
            "out vec2 vUV;\n" +
            "out float vLife;\n" +
            "out float vRot;\n" +
            "void main() {\n" +
            "  float life = fract(iOrigin.w + uTime * 0.16);\n" +
            "  float lift = pow(life, 0.78) * iWind.y;\n" +
            "  float drift = pow(life, 1.68) * 4.6;\n" +
            "  float curlAng = life * 5.4 + iParams.x + uTime * 0.85;\n" +
            "  float curlAmp = pow(life, 1.15) * 0.68;\n" +
            "  vec3 p;\n" +
            "  p.x = iOrigin.x + iWind.x * drift - iWind.z * sin(curlAng) * curlAmp;\n" +
            "  p.y = iOrigin.y + lift + cos(curlAng * 1.3) * life * 0.25;\n" +
            "  p.z = iOrigin.z + iWind.z * drift + iWind.x * cos(curlAng) * curlAmp;\n" +
            "  float s = mix(0.88, 4.35, pow(life, 0.72)) * iParams.y;\n" +
            "  vec4 vp = viewMatrix * vec4(p, 1.0);\n" +
            "  vp.xy += aPos.xy * s;\n" +
            "  vLife = life;\n" +
            "  vRot = iParams.x + uTime * iWind.w;\n" +
            "  vUV = aPos.xy + vec2(0.5);\n" +
            "  gl_Position = projectionMatrix * vp;\n" +
            "}\n";

        // The plume fragment stage. The reference samples a smoke-cloud bitmap
        // with `.r` = billow light and `.g` = hemisphere light; here a 3-octave
        // value-noise fbm (rotated with the puff) stands in for that texture, so
        // the city needs no extra bitmap and the pattern is a pure function of
        // the rotated uv + curl seed.
        public static const FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec2 vUV;\n" +
            "in float vLife;\n" +
            "in float vRot;\n" +
            "uniform vec3 uSkyTop;\n" +
            "uniform vec3 uSkyHorizon;\n" +
            "uniform vec3 uSun;\n" +
            "out vec4 fragColor;\n" +
            "float hash(vec2 p) {\n" +
            "  return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);\n" +
            "}\n" +
            "float vnoise(vec2 p) {\n" +
            "  vec2 i = floor(p);\n" +
            "  vec2 f = fract(p);\n" +
            "  f = f * f * (3.0 - 2.0 * f);\n" +
            "  float a = hash(i);\n" +
            "  float b = hash(i + vec2(1.0, 0.0));\n" +
            "  float c = hash(i + vec2(0.0, 1.0));\n" +
            "  float d = hash(i + vec2(1.0, 1.0));\n" +
            "  return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);\n" +
            "}\n" +
            "float fbm(vec2 p) {\n" +
            "  float v = 0.0;\n" +
            "  float a = 0.5;\n" +
            "  for (int i = 0; i < 3; i++) {\n" +
            "    v += a * vnoise(p);\n" +
            "    p = p * 2.03 + vec2(17.3, 9.1);\n" +
            "    a *= 0.5;\n" +
            "  }\n" +
            "  return v;\n" +
            "}\n" +
            "void main() {\n" +
            "  vec2 q = vUV - 0.5;\n" +
            "  float ca = cos(vRot);\n" +
            "  float sa = sin(vRot);\n" +
            "  vec2 r = vec2(q.x * ca - q.y * sa, q.x * sa + q.y * ca);\n" +
            "  float rad = length(r) * 2.0;\n" +
            "  float mask = smoothstep(1.0, 0.22, rad);\n" +
            "  float n = fbm(r * 2.4 + vec2(vRot, vRot * 1.31));\n" +
            "  float dens = mask * smoothstep(0.18, 0.72, n);\n" +
            "  float fadeIn = smoothstep(0.0, 0.08, vLife);\n" +
            "  float fadeOut = pow(clamp(1.0 - vLife, 0.0, 1.0), 1.45);\n" +
            "  float alpha = clamp(dens * fadeIn * fadeOut * 0.60, 0.0, 0.72);\n" +
            "  if (alpha < 0.008) discard;\n" +
            "  float nozzle = smoothstep(0.32, 0.0, vLife) * 0.32;\n" +
            "  float shade = clamp(n * 0.48 + (0.6 + 0.4 * n) * 0.52 + nozzle, 0.0, 1.0);\n" +
            "  vec3 cShadow = mix(vec3(0.31, 0.37, 0.45), uSkyTop, 0.22);\n" +
            "  vec3 cMid = mix(vec3(0.78, 0.82, 0.88), uSkyHorizon, 0.18);\n" +
            "  vec3 cLit = mix(vec3(1.0, 1.0, 1.0), uSun, 0.22);\n" +
            "  vec3 col = mix(cShadow, cMid, smoothstep(0.0, 0.55, shade));\n" +
            "  col = mix(col, cLit, smoothstep(0.42, 0.96, shade));\n" +
            "  fragColor = vec4(col, alpha);\n" +
            "}\n";

        public var mesh:Mesh;
        public var puffs:int = 0;

        private var _mat:ShaderMaterial;

        public function Steam(sites:Array)
        {
            var per:int = PUFFS_PER_STACK;
            var n:int = sites.length * per;
            puffs = n;

            var origin:Vector.<Number> = new Vector.<Number>(n * 4, false);
            var wind:Vector.<Number> = new Vector.<Number>(n * 4, false);
            var params:Vector.<Number> = new Vector.<Number>(n * 4, false);
            var cur:int = 0;
            var s:int;
            var p:int;
            for (s = 0; s < sites.length; s++)
            {
                var st:Object = sites[s];
                var sx:Number = Number(st["x"]);
                var sz:Number = Number(st["z"]);
                var wx:Number = Number(st["wx"]);
                var wz:Number = Number(st["wz"]);
                for (p = 0; p < per; p++)
                {
                    var i4:int = cur * 4;
                    // Same de-correlation the reference uses: phase spread per
                    // stack, alternating spin direction, a curl seed and a size
                    // multiplier per puff.
                    var phase:Number = (p + ((s * 0.37) % 1.0)) / per;
                    var spinDir:Number = ((p % 2) == 0) ? 1.0 : -1.0;
                    var spinSpeed:Number = spinDir * (0.28 + ((p * 0.19 + s * 0.13) % 0.45));
                    var curlSeed:Number = (p * 1.73 + s * 2.41) % (Math.PI * 2);
                    var scaleMul:Number = 0.86 + ((p * 0.31 + s * 0.17) % 0.36);
                    origin[i4] = sx;
                    origin[i4 + 1] = MOUTH_Y;
                    origin[i4 + 2] = sz;
                    origin[i4 + 3] = phase;
                    wind[i4] = wx;
                    wind[i4 + 1] = 7.4;
                    wind[i4 + 2] = wz;
                    wind[i4 + 3] = spinSpeed;
                    params[i4] = curlSeed;
                    params[i4 + 1] = scaleMul;
                    params[i4 + 2] = 0;
                    params[i4 + 3] = 0;
                    cur++;
                }
            }

            // One unit quad (xy in [-0.5, 0.5]), two triangles, CCW.
            var pos:Vector.<Number> = new Vector.<Number>(12, false);
            pos[0] = -0.5; pos[1] = -0.5; pos[2] = 0;
            pos[3] = 0.5;  pos[4] = -0.5; pos[5] = 0;
            pos[6] = 0.5;  pos[7] = 0.5;  pos[8] = 0;
            pos[9] = -0.5; pos[10] = 0.5; pos[11] = 0;
            var idx:Vector.<Number> = new Vector.<Number>(6, false);
            idx[0] = 0; idx[1] = 1; idx[2] = 2;
            idx[3] = 0; idx[4] = 2; idx[5] = 3;

            var oa:BufferAttribute = new BufferAttribute(origin, 4);
            oa.divisor = 1;
            var wa:BufferAttribute = new BufferAttribute(wind, 4);
            wa.divisor = 1;
            var pa:BufferAttribute = new BufferAttribute(params, 4);
            pa.divisor = 1;

            var geo:BufferGeometry = new BufferGeometry();
            geo.setAttribute("position", new BufferAttribute(pos, 3));
            geo.setAttribute("iOrigin", oa);
            geo.setAttribute("iWind", wa);
            geo.setAttribute("iParams", pa);
            geo.setIndex(new BufferAttribute(idx, 1));

            _mat = new ShaderMaterial();
            _mat.vertexShader = VS;
            _mat.fragmentShader = FS;
            _mat.transparent = true;
            _mat.depthWrite = false;
            _mat.toneMapped = false;
            _mat.side = Material.FrontSide;
            _mat.setUniformValue("uTime", 0.0);
            // Display-referred defaults until setSky() runs on the first clock
            // tick (NycM36.setHour), so the first frame is never black vapour.
            _mat.setUniformValue("uSkyTop", [0.18, 0.42, 0.69]);
            _mat.setUniformValue("uSkyHorizon", [0.73, 0.82, 0.91]);
            _mat.setUniformValue("uSun", [1.0, 1.0, 1.0]);

            mesh = new Mesh(geo, _mat);
            mesh.name = "steam-plume";
            // The plume must not enter the shadow map: CityShadow renders every
            // castShadow mesh with its own depth shader, which has no instanced
            // animation, so it would stamp unit quads at the origin.
            mesh.castShadow = false;
            mesh.receiveShadow = false;
            // Transparent pass, drawn after the opaque city and after the
            // transparent base pass (the same slot the reference's renderOrder=2
            // gives its sprites).
            mesh.renderOrder = 2;
            mesh.frustumCulled = false;
        }

        // Per frame: the only thing that changes is the clock the vertex stage
        // reads. setUniformValue mutates the existing key (no version bump).
        public function update(time:Number):void
        {
            _mat.setUniformValue("uTime", time);
        }

        // Sky tint: the reference mixes the vapour towards the sky top, the sky
        // horizon and the sun colour. The sky rig keeps those as sRGB hex and
        // the plume is display-referred, so the channels are taken straight
        // (no linearisation).
        public function setSky(zenithHex:uint, horizonHex:uint, sunHex:uint):void
        {
            _mat.setUniformValue("uSkyTop", [((zenithHex >> 16) & 0xFF) / 255.0,
                                             ((zenithHex >> 8) & 0xFF) / 255.0,
                                             (zenithHex & 0xFF) / 255.0]);
            _mat.setUniformValue("uSkyHorizon", [((horizonHex >> 16) & 0xFF) / 255.0,
                                                 ((horizonHex >> 8) & 0xFF) / 255.0,
                                                 (horizonHex & 0xFF) / 255.0]);
            _mat.setUniformValue("uSun", [((sunHex >> 16) & 0xFF) / 255.0,
                                          ((sunHex >> 8) & 0xFF) / 255.0,
                                          (sunHex & 0xFF) / 255.0]);
        }

        // Resolve the site table against the fixture: street number -> z,
        // avenue name -> centreline x and the width of the segment covering that
        // z (avenues are [z0, z1, width, lanes, dir]). A row whose street or
        // avenue segment is not in the window is dropped, not clamped.
        public static function sites(data:CityData):Array
        {
            var out:Array = [];
            if (data == null) return out;
            var i:int;
            var j:int;
            for (i = 0; i < SITE_TABLE.length; i++)
            {
                var row:Array = SITE_TABLE[i];
                var aveName:String = String(row[0]);
                var streetNo:int = int(row[1]);
                var side:Number = Number(row[2]);
                var wx:Number = Number(row[3]);
                var wz:Number = Number(row[4]);

                var sz:Number = 0;
                var haveStreet:Boolean = false;
                for (j = 0; j < data.streets.length; j++)
                {
                    var st:Object = data.streets[j];
                    if (int(st["n"]) == streetNo)
                    {
                        sz = Number(st["z"]);
                        haveStreet = true;
                        break;
                    }
                }
                if (!haveStreet) continue;
                var z:Number = sz + STREET_OFFSET;

                var ax:Number = 0;
                var aw:Number = 0;
                var haveAve:Boolean = false;
                for (j = 0; j < data.avenues.length; j++)
                {
                    var av:Object = data.avenues[j];
                    if (String(av["name"]) != aveName) continue;
                    var segs:Array = av["segs"] as Array;
                    var k:int;
                    for (k = 0; k < segs.length; k++)
                    {
                        var seg:Array = segs[k] as Array;
                        var z0:Number = Math.min(Number(seg[0]), Number(seg[1]));
                        var z1:Number = Math.max(Number(seg[0]), Number(seg[1]));
                        if (z > z0 && z < z1)
                        {
                            ax = Number(av["x"]);
                            aw = Number(seg[2]);
                            haveAve = true;
                            break;
                        }
                    }
                    break;
                }
                if (!haveAve) continue;

                out.push({ x: ax + side * (aw * 0.5 * SIDE_FRAC), z: z, wx: wx, wz: wz });
            }
            return out;
        }
    }
}
