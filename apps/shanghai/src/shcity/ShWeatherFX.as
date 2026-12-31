// ShWeatherFX.as -- camera-following rain streak curtain for the plum-rain night preset.
//
// Uses an unlit MeshBasicMaterial with a procedurally drawn BitmapData of slanted rain
// streaks. Mirrored into CityNative's UNLIT native channel via CityNative.addTree, so it
// never touches AGAL and never adds shadow/probe cost.

package shcity
{
    import flash.display.BitmapData;
    import flash.display.Graphics;
    import flash.display.Shape;

    import asaot.three.core.BufferAttribute;
    import asaot.three.core.BufferGeometry;
    import asaot.three.geometries.CylinderGeometry;
    import asaot.three.materials.Material;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.objects.Group;
    import asaot.three.objects.Mesh;
    import asaot.three.textures.Texture;

    public class ShWeatherFX
    {
        public var root:Group = new Group();

        private var _rainMesh:Mesh = null;
        private var _rainMat:MeshBasicMaterial = null;
        private var _seed:Number = 93017;

        private function _nextR():Number {
            _seed = (_seed * 16807) % 2147483647;
            return _seed / 2147483647;
        }

        public function ShWeatherFX()
        {
            root.name = "shanghai-weather-fx";
            buildRain();
        }

        private function buildRain():void
        {
            // Draw slanted translucent rain streaks into a seamless-ish tile bitmap.
            var w:int = 512, h:int = 512;
            var bmp:BitmapData = new BitmapData(w, h, true, 0x00000000);
            var shape:Shape = new Shape();
            var g:Graphics = shape.graphics;
            // Deterministic LCG so every run has identical rain layout
            for (var i:int = 0; i < 1400; i++) {
                var x:Number = _nextR() * w;
                var y:Number = _nextR() * h;
                var len:Number = 18 + _nextR() * 16;
                var alpha:Number = 0.20 + _nextR() * 0.26;
                g.lineStyle(1, 0xc4d8f2, alpha);
                g.moveTo(x, y);
                g.lineTo(x - len * 0.14, y + len);
                if (x < 36) {
                    g.moveTo(x + w, y);
                    g.lineTo(x + w - len * 0.14, y + len);
                }
            }
            bmp.draw(shape);

            var tex:Texture = new Texture(bmp);
            tex.wrapS = Texture.RepeatWrapping;
            tex.wrapT = Texture.RepeatWrapping;
            tex.magFilter = Texture.LinearFilter;
            tex.minFilter = Texture.LinearFilter;
            tex.generateMipmaps = false;

            var geo:CylinderGeometry = new CylinderGeometry(28, 28, 60, 32, 1, true);
            // Tile texture 3x around circumference and 2x over 60 m height -> one vertical tile = 30 m
            var uvAttr:BufferAttribute = geo.getAttribute("uv") as BufferAttribute;
            if (uvAttr != null && uvAttr.array != null) {
                var arr:Object = uvAttr.array;
                for (var k:int = 0; k < uvAttr.array.length; k += 2) {
                    arr[k] = Number(arr[k]) * 10.0;
                    arr[k + 1] = Number(arr[k + 1]) * 3.0;
                }
            }

            _rainMat = new MeshBasicMaterial();
            _rainMat.name = "rain-streaks";
            _rainMat.map = tex;
            _rainMat.color.setHex(0xdceaff);
            _rainMat.transparent = true;
            _rainMat.opacity = 0.55;
            _rainMat.depthWrite = false;
            _rainMat.side = Material.DoubleSide;
            _rainMat.fog = false;

            _rainMesh = new Mesh(geo, _rainMat);
            _rainMesh.name = "rain-curtain";
            _rainMesh.frustumCulled = false;
            _rainMesh.castShadow = false;
            _rainMesh.receiveShadow = false;
            _rainMesh.renderOrder = 900;
            root.add(_rainMesh);
            root.visible = false;
        }

        public function update(elapsed:Number, camPos:Object, rain:Number):void
        {
            root.visible = rain > 0.01;
            if (!root.visible || _rainMesh == null) return;
            // One vertical bitmap repeat = 60 m / 3 = 20 m; wrap offset modulo 20 m for seamless fall
            var fall:Number = (elapsed * 58.0) % 20.0;
            _rainMesh.position.set(Number(camPos.x), Number(camPos.y) - 10.0 - fall, Number(camPos.z));
            _rainMat.opacity = 0.26 + 0.12 * rain;
        }
    }
}
