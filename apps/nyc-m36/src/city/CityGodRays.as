// CityGodRays -- the six golden-hour canyon sun shafts (tsl-materials.js
// createGodRayMaterial, street-details.js §2B).
//
// Each shaft is a 54 x 92 m double-sided additive plane hanging in a Midtown
// cross-street canyon, tilted by Euler (0.12, rotY, rotZ); its opacity is
// radialMask * rays * angleFade * sunActive * 0.065, where
//   radialMask   = smoothstep(0.96, 0.18, |(uv - 0.5) * 2|)
//   rays         = noise2D(uv.x * 7.5 + time * 0.06, uv.y * 1.8) * 0.45 + 0.55
//   angleFade    = smoothstep(0.15, 0.65, |dot(viewDir, normal)|)
//   sunActive    = clamp(1.45 - interiorGlow * 0.95, 0.08, 1.0)
// and the colour is mix(uSunColor, uSkyHorizonColor, 0.35). Everything fades
// out at dusk because interiorGlow rises from 0.24 (midday) to 1.55 (midnight).
//
// ONE draw for all six shafts: the transforms are baked into a 24-vertex world
// geometry (a quad per shaft), the shader reads the baked world position and
// normal, and the camera position is the renderer's auto uniform. The shafts
// therefore never move; only uTime, the colour and sunActive change per frame.
//
// The six positions are the reference's (authored on the former compressed grid)
// mapped through fromOldFrame()'s piecewise tables (city-config.js OLD_AVE_X /
// OLD_ST_Z) -- computed once and written here as metres: 34th & 5th, 42nd & 5th,
// 42nd & Park/Lexington, 47th & 6th, Times Square, 59th & Central Park South.
package city
{
    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.materials.Material;
    import asaot.three.materials.ShaderMaterial;
    import asaot.three.objects.Mesh;

    public class CityGodRays
    {
        // x, y, z, rotY, rotZ (rotX is 0.12 for every shaft).
        private static const SITES:Array = [
            [0,    42, 640.5,   0.32, -0.46],
            [0,    44, 0.3,     0.28, -0.44],
            [389,  46, 0.3,     0.25, -0.45],
            [-310, 42, -244.6,  0.30, -0.44],
            [-582, 40, -85.4,   0.35, -0.42],
            [-155, 48, -1290.1, 0.28, -0.46]
        ];
        private static const SHAFT_W:Number = 54;
        private static const SHAFT_H:Number = 92;
        private static const TILT_X:Number = 0.12;

        public var mesh:Mesh;
        private var _mat:ShaderMaterial;

        public static const VS:String =
            "#version 300 es\n" +
            "layout(location = 0) in vec3 aPos;\n" +
            "layout(location = 1) in vec3 aNormal;\n" +
            "layout(location = 2) in vec2 aUV;\n" +
            "uniform mat4 projectionMatrix;\n" +
            "uniform mat4 modelViewMatrix;\n" +
            "out vec3 vPos;\n" +
            "out vec3 vNormal;\n" +
            "out vec2 vUV;\n" +
            "void main() {\n" +
            "  vPos = aPos;\n" +
            "  vNormal = aNormal;\n" +
            "  vUV = aUV;\n" +
            "  gl_Position = projectionMatrix * modelViewMatrix * vec4(aPos, 1.0);\n" +
            "}\n";

        public static const FS:String =
            "#version 300 es\n" +
            "precision highp float;\n" +
            "in vec3 vPos;\n" +
            "in vec3 vNormal;\n" +
            "in vec2 vUV;\n" +
            "uniform vec3 cameraPosition;\n" +
            "uniform float uTime;\n" +
            "uniform vec3 uRayColor;\n" +
            "uniform float uSunActive;\n" +
            "out vec4 fragColor;\n" +
            "float hash12(vec2 p) {\n" +
            "  vec3 p3 = fract(vec3(p.xyx) * 0.1031);\n" +
            "  p3 += dot(p3, p3.yzx + 33.33);\n" +
            "  return fract((p3.x + p3.y) * p3.z);\n" +
            "}\n" +
            "float vnoise(vec2 p) {\n" +
            "  vec2 i = floor(p);\n" +
            "  vec2 f = fract(p);\n" +
            "  f = f * f * (3.0 - 2.0 * f);\n" +
            "  float a = hash12(i);\n" +
            "  float b = hash12(i + vec2(1.0, 0.0));\n" +
            "  float c = hash12(i + vec2(0.0, 1.0));\n" +
            "  float d = hash12(i + vec2(1.0, 1.0));\n" +
            "  return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);\n" +
            "}\n" +
            "void main() {\n" +
            "  vec2 p = vUV;\n" +
            "  float radialDist = length((p - 0.5) * 2.0);\n" +
            "  float radialMask = smoothstep(0.96, 0.18, radialDist);\n" +
            "  float rays = vnoise(vec2(p.x * 7.5 + uTime * 0.06, p.y * 1.8)) * 0.45 + 0.55;\n" +
            "  vec3 viewDir = normalize(cameraPosition - vPos);\n" +
            "  float angleFade = smoothstep(0.15, 0.65, abs(dot(viewDir, normalize(vNormal))));\n" +
            "  float opacity = radialMask * rays * angleFade * uSunActive * 0.065;\n" +
            "  fragColor = vec4(uRayColor, opacity);\n" +
            "}\n";

        public function CityGodRays()
        {
            var pos:Vector.<Number> = new Vector.<Number>();
            var nrm:Vector.<Number> = new Vector.<Number>();
            var uv:Vector.<Number> = new Vector.<Number>();
            var idx:Vector.<Number> = new Vector.<Number>();
            var hw:Number = SHAFT_W * 0.5;
            var hh:Number = SHAFT_H * 0.5;
            var scratch:Vector.<Number> = new Vector.<Number>(3, false);
            var i:int;
            for (i = 0; i < SITES.length; i++)
            {
                var s:Array = SITES[i] as Array;
                var ox:Number = Number(s[0]);
                var oy:Number = Number(s[1]);
                var oz:Number = Number(s[2]);
                var ry:Number = Number(s[3]);
                var rz:Number = Number(s[4]);
                var base:int = pos.length / 3;
                // PlaneGeometry corners: bottom-left, bottom-right, top-right,
                // top-left, CCW seen from local +Z.
                var cx:Array = [-hw, hw, hw, -hw];
                var cy:Array = [-hh, -hh, hh, hh];
                var k:int;
                for (k = 0; k < 4; k++)
                {
                    _rot(Number(cx[k]), Number(cy[k]), 0, TILT_X, ry, rz, scratch);
                    pos.push(ox + scratch[0], oy + scratch[1], oz + scratch[2]);
                    uv.push(k == 1 || k == 2 ? 1 : 0, k >= 2 ? 1 : 0);
                }
                _rot(0, 0, 1, TILT_X, ry, rz, scratch);
                for (k = 0; k < 4; k++) nrm.push(scratch[0], scratch[1], scratch[2]);
                idx.push(base, base + 1, base + 2, base, base + 2, base + 3);
            }

            var geo:BufferGeometry = new BufferGeometry();
            geo.setAttribute("position", new BufferAttribute(pos, 3));
            geo.setAttribute("normal", new BufferAttribute(nrm, 3));
            geo.setAttribute("uv", new BufferAttribute(uv, 2));
            geo.setIndex(new BufferAttribute(idx, 1));

            _mat = new ShaderMaterial();
            _mat.name = "god-rays";
            _mat.vertexShader = VS;
            _mat.fragmentShader = FS;
            _mat.transparent = true;
            _mat.depthWrite = false;
            _mat.blending = Material.AdditiveBlending;
            _mat.side = Material.DoubleSide;
            _mat.fog = false;
            _mat.setUniformValue("uTime", 0.0);
            _mat.setUniformValue("uRayColor", [1.0, 0.93, 0.82]);
            _mat.setUniformValue("uSunActive", 1.0);

            mesh = new Mesh(geo, _mat);
            mesh.name = "god-rays";
            mesh.castShadow = false;
            mesh.receiveShadow = false;
            mesh.renderOrder = 2;
            mesh.frustumCulled = false;
        }

        // Euler 'XYZ' (three's default): world = Rx * Ry * Rz * local.
        private static function _rot(lx:Number, ly:Number, lz:Number,
                                     rx:Number, ry:Number, rz:Number,
                                     out:Vector.<Number>):void
        {
            var c:Number = Math.cos(rz);
            var s:Number = Math.sin(rz);
            var x1:Number = lx * c - ly * s;
            var y1:Number = lx * s + ly * c;
            var z1:Number = lz;
            c = Math.cos(ry); s = Math.sin(ry);
            var x2:Number = x1 * c + z1 * s;
            var y2:Number = y1;
            var z2:Number = -x1 * s + z1 * c;
            c = Math.cos(rx); s = Math.sin(rx);
            out[0] = x2;
            out[1] = y2 * c - z2 * s;
            out[2] = y2 * s + z2 * c;
        }

        // The shared FX clock (the same seconds the steam plume reads).
        public function update(time:Number):void
        {
            _mat.setUniformValue("uTime", time);
        }

        // Colour = mix(sun, horizon, 0.35) in display space (the sky rig's sRGB
        // hex); the shafts are additive and faint (opacity <= 0.065).
        public function setSky(sunHex:uint, horizonHex:uint):void
        {
            var sr:Number = ((sunHex >> 16) & 0xFF) / 255.0;
            var sg:Number = ((sunHex >> 8) & 0xFF) / 255.0;
            var sb:Number = (sunHex & 0xFF) / 255.0;
            var hr:Number = ((horizonHex >> 16) & 0xFF) / 255.0;
            var hg:Number = ((horizonHex >> 8) & 0xFF) / 255.0;
            var hb:Number = (horizonHex & 0xFF) / 255.0;
            _mat.setUniformValue("uRayColor", [sr + (hr - sr) * 0.35,
                                              sg + (hg - sg) * 0.35,
                                              sb + (hb - sb) * 0.35]);
        }

        // clamp(1.45 - interiorGlow * 0.95, 0.08, 1.0): full at midday, 0.08 at
        // midnight. City.setNight drives it from its interior-glow value.
        public function setSunActive(v:Number):void
        {
            _mat.setUniformValue("uSunActive", v);
        }
    }
}
