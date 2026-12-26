// GLBの3Dモデルを、ドラッグで回せるようにページいっぱいへ描く。ページとファイルは MediaWebView.swift が渡す。
import {
    AnimationMixer, Box3, PerspectiveCamera, PMREMGenerator, Scene, Timer, Vector3, WebGLRenderer,
} from "three";
import { OrbitControls } from "three/addons/controls/OrbitControls.js";
import { RoomEnvironment } from "three/addons/environments/RoomEnvironment.js";
import { GLTFLoader } from "three/addons/loaders/GLTFLoader.js";

let playing = true;
let animate = () => {};
export const toggle = () => { playing = !playing; animate(); };

async function show() {
    const renderer = new WebGLRenderer({ alpha: true, antialias: true });
    renderer.setPixelRatio(devicePixelRatio);
    const scene = new Scene();
    // 光源を持たないモデルが多いので、部屋の明かりで照らす。
    scene.environment = new PMREMGenerator(renderer).fromScene(new RoomEnvironment(), 0.04).texture;

    const { scene: model, animations } = await new GLTFLoader().loadAsync("file");
    scene.add(model);
    const box = new Box3().setFromObject(model);
    const center = box.getCenter(new Vector3());
    const radius = box.getSize(new Vector3()).length() / 2 || 1;

    const camera = new PerspectiveCamera(35, 1, radius / 100, radius * 100);
    const controls = new OrbitControls(camera, renderer.domElement);
    controls.target.copy(center);
    // 縦長と横長のどちらのペインでも全体が入る距離へ、斜め前から置く。
    const place = () => {
        const vertical = camera.fov * Math.PI / 360;
        const horizontal = Math.atan(Math.tan(vertical) * camera.aspect);
        const distance = radius / Math.sin(Math.min(vertical, horizontal));
        camera.position.copy(center).addScaledVector(new Vector3(0.4, 0.25, 1).normalize(), distance);
        controls.update();
    };
    // 動きの無いモデルは、見え方が変わったときだけ描く。
    const render = () => renderer.render(scene, camera);
    controls.addEventListener("change", render);
    renderer.domElement.addEventListener("webglcontextrestored", render);
    let moved = false;
    controls.addEventListener("start", () => { moved = true; });
    const resize = () => {
        if (!innerWidth || !innerHeight) return;
        renderer.setSize(innerWidth, innerHeight);
        camera.aspect = innerWidth / innerHeight;
        camera.updateProjectionMatrix();
        // 利用者が決めた向きと距離は、大きさが変わっても残す。
        if (!moved) place();
        render();
    };
    resize();
    addEventListener("resize", resize);
    document.body.append(renderer.domElement);

    const mixer = new AnimationMixer(model);
    if (!animations[0]) return;
    mixer.clipAction(animations[0]).play();
    const timer = new Timer();
    animate = () => {
        // 止めていた間の時間を進めない。
        timer.reset();
        renderer.setAnimationLoop(playing ? () => {
            timer.update();
            mixer.update(timer.getDelta());
            render();
        } : null);
    };
    animate();
}

show().catch(() => webkit.messageHandlers.failed.postMessage(null));
