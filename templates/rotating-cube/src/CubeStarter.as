// Minimal default-AGAL Stage3DApp starter (AOT and AIR/adl).
package
{
    import flash.system.System;

    import asaot.three.app.Stage3DApp;
    import asaot.three.cameras.PerspectiveCamera;
    import asaot.three.geometries.BoxGeometry;
    import asaot.three.materials.MeshBasicMaterial;
    import asaot.three.objects.Mesh;
    import asaot.three.scenes.Scene;

    public class CubeStarter extends Stage3DApp
    {
        private var _cube:Mesh;

        override protected function createScene():void
        {
            _scene = new Scene();
            _camera = new PerspectiveCamera(75, stage.stageWidth / stage.stageHeight, 0.1, 100);
            _camera.position.set(0, 0, 5);

            var material:MeshBasicMaterial = new MeshBasicMaterial();
            material.color.setHex(0x2563eb);

            _cube = new Mesh(new BoxGeometry(2, 2, 2), material);
            _scene.add(_cube);

            System.output("CUBE_SCENE_READY\n");
        }

        override protected function updateFrame(elapsedMs:Number):void
        {
            _cube.rotation.x += 0.01;
            _cube.rotation.y += 0.02;
        }

        // Runs after the host's render() and present(): first-frame closure proof.
        private var _presented:Boolean = false;
        override protected function afterFrame(elapsedMs:Number):void
        {
            if (_presented) return;
            _presented = true;
            System.output("CUBE_FRAME_1_PRESENTED\n");
        }
    }
}
