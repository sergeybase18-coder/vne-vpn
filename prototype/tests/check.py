"""Автопроверка прототипа VNE (headless Chrome + программная отрисовка WebGL SwiftShader).
Запуск: python3 check.py  -> печатает JSON-отчёт и сохраняет снимки в ./out
"""
import asyncio, json, math, os
from playwright.async_api import async_playwright
from PIL import Image, ImageChops

HERE = os.path.dirname(os.path.abspath(__file__))
URL = 'file://' + os.path.abspath(os.path.join(HERE, '../web/index.html'))
OUT = os.path.join(HERE, 'out'); os.makedirs(OUT, exist_ok=True)
ARGS = ['--use-angle=swiftshader', '--enable-unsafe-swiftshader', '--ignore-gpu-blocklist']
R = {}

def diff_outside(a, b, box):
    A, B = Image.open(a).convert('RGB'), Image.open(b).convert('RGB')
    m = Image.new('L', A.size, 255)
    m.paste(0, tuple(int(v) for v in box))
    d = ImageChops.difference(A, B)
    d = Image.composite(d, Image.new('RGB', A.size), m)
    return max(d.getextrema()[i][1] for i in range(3))

async def page(b, w, h, dpr=1):
    pg = await b.new_page(viewport={'width': w, 'height': h}, device_scale_factor=dpr)
    errs = []; pg.on('pageerror', lambda e: errs.append(str(e)))
    await pg.goto(URL); await pg.wait_for_timeout(400)
    return pg, errs

async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch(executable_path='/usr/bin/google-chrome', args=ARGS)

        # 1. Вращение: 2+ полных оборота в реальном цикле кадров (ускорение времени x12)
        pg, errs = await page(b, 430, 932)
        await pg.evaluate('__vne.traceOn=true; __vne.timeScale=12')
        await pg.wait_for_function('__vne.phase > 4*Math.PI + 0.3', timeout=120000, polling=200)
        tr = await pg.evaluate('__vne.trace.map(x=>x[0])')
        steps = [tr[i+1]-tr[i] for i in range(len(tr)-1)]
        # угол поворота между соседними кадрами по матрицам ориентации
        angs = await pg.evaluate('''(()=>{const t=__vne.trace.map(x=>x[0]);const o=__vne.orientation;let r=[];let p=o(t[0]);
          for(let i=1;i<t.length;i++){const m=o(t[i]);let tr=0;for(let k=0;k<9;k++)tr+=m[k]*p[k];
          r.push(Math.acos(Math.min(1,Math.max(-1,(tr-1)/2)))*180/Math.PI);p=m;}return r;})()''')
        ratio = [angs[i]/max(steps[i],1e-9) for i in range(len(steps))]   # угол/шаг фазы ≈ константа => нет скачков
        R['rotation'] = {'frames': len(tr), 'turns': round((tr[-1]-tr[0])/(2*math.pi), 2),
            'phase_monotonic': all(s > 0 for s in steps),
            'max_angle_step_deg': round(max(angs), 3),
            'angle_per_phase_min_max': [round(min(ratio), 2), round(max(ratio), 2)],
            'jump_detected': max(ratio) > 1.6*min(ratio) * 1.5}
        await pg.evaluate('__vne.traceOn=false; __vne.timeScale=1')

        # 1б. То же в реальном времени (x1): 2 оборота при периоде 18 с ≈ 36 с
        await pg.evaluate('__vne.trace.length=0; __vne.timeScale=1; __vne_setPhase(0); __vne.traceOn=true')
        await pg.wait_for_function('__vne.phase > 4*Math.PI', timeout=120000, polling=500)
        t1 = await pg.evaluate('__vne.trace.map(x=>x[0])')
        st1 = [t1[i+1]-t1[i] for i in range(len(t1)-1)]
        R['rotation_realtime'] = {'frames': len(t1), 'turns': round((t1[-1]-t1[0])/(2*math.pi), 2),
            'phase_monotonic': all(x > 0 for x in st1), 'max_phase_step_deg': round(max(st1)*180/math.pi, 3),
            'median_phase_step_deg': round(sorted(st1)[len(st1)//2]*180/math.pi, 3)}
        await pg.evaluate('__vne.traceOn=false')

        # 2. Граница цикла: ориентация при фазе 0 и 4π даёт идентичный кадр
        await pg.evaluate('__vne.timeScale=0')
        box = await (await pg.query_selector('#ring')).bounding_box()
        clip = {'x': box['x'], 'y': box['y'], 'width': box['width'], 'height': box['height']}
        await pg.evaluate('__vne_setPhase(0)'); await pg.wait_for_timeout(200)
        await pg.screenshot(path=f'{OUT}/loop0.png', clip=clip)
        await pg.evaluate('__vne_setPhase(4*Math.PI)'); await pg.wait_for_timeout(200)
        await pg.screenshot(path=f'{OUT}/loop4pi.png', clip=clip)
        d = ImageChops.difference(Image.open(f'{OUT}/loop0.png').convert('RGB'), Image.open(f'{OUT}/loop4pi.png').convert('RGB'))
        R['loop_boundary'] = {'max_pixel_diff_phase0_vs_4pi': max(c[1] for c in d.getextrema())}

        # 3. Неподвижность фона и интерфейса (всё, кроме холста кольца)
        await pg.evaluate('__vne.timeScale=1')
        await pg.screenshot(path=f'{OUT}/static_a.png'); await pg.wait_for_timeout(1500)
        await pg.screenshot(path=f'{OUT}/static_b.png')
        R['static'] = {'max_pixel_diff_outside_ring': diff_outside(f'{OUT}/static_a.png', f'{OUT}/static_b.png',
                        (box['x'], box['y'], box['x']+box['width'], box['y']+box['height'])),
                       'background_renders': await pg.evaluate('__vne.bgRenders')}

        # 4. Переходы состояний: изменения за кадр малы (нет мигания)
        await pg.evaluate('__vne.trace.length=0; __vne.traceOn=true')
        for st, wait in [('connecting', 2900), ('switch', 2400), ('error', 1500), ('off', 1500)]:
            await pg.evaluate(f'__vne.setState("{st}")'); await pg.wait_for_timeout(wait)
        t = await pg.evaluate('__vne.trace')
        dmax = lambda k: max(abs(t[i+1][k]-t[i][k]) for i in range(len(t)-1))
        R['transitions'] = {'frames': len(t), 'max_glow_amount_step': round(dmax(2), 4),
            'max_color_step_rgb': [round(dmax(k), 4) for k in (3, 4, 5)],
            'max_speed_step_rad_s': round(dmax(1), 4)}
        states_seen = await pg.evaluate('__vne.state')
        R['transitions']['final_state'] = states_seen
        await pg.evaluate('__vne.traceOn=false')

        # 5. FPS 60 / эконом 30 (программная отрисовка — не показатель реального устройства)
        await pg.evaluate('__vne.setState("off")'); await pg.wait_for_timeout(2200)
        fps60 = await pg.evaluate('__vne.fps')
        await pg.click('[data-tab="diag"]'); await pg.click('[data-anim="30"]'); await pg.click('[data-tab="home"]')
        await pg.wait_for_timeout(2300); fps30 = await pg.evaluate('__vne.fps')
        R['fps'] = {'mode60': round(fps60, 1), 'mode30': round(fps30, 1)}

        # 6. Отключение анимации и пауза при сворачивании/уходе с главной
        await pg.click('[data-tab="diag"]'); await pg.click('[data-anim="0"]'); await pg.click('[data-tab="home"]')
        await pg.wait_for_timeout(5000); a = await pg.evaluate('__vne.phase'); await pg.wait_for_timeout(1000)
        R['anim_off_phase_frozen'] = abs(await pg.evaluate('__vne.phase') - a) < 1e-6
        await pg.click('[data-tab="diag"]'); await pg.click('[data-anim="60"]'); await pg.click('[data-tab="home"]'); await pg.wait_for_timeout(500)
        await pg.evaluate('''Object.defineProperty(document,'hidden',{configurable:true,get:()=>true});document.dispatchEvent(new Event('visibilitychange'))''')
        a = await pg.evaluate('__vne.phase'); await pg.wait_for_timeout(1000)
        R['hidden_render_stopped'] = abs(await pg.evaluate('__vne.phase') - a) < 1e-6
        await pg.evaluate('''Object.defineProperty(document,'hidden',{configurable:true,get:()=>false});document.dispatchEvent(new Event('visibilitychange'))''')
        await pg.wait_for_timeout(500); a = await pg.evaluate('__vne.phase'); await pg.wait_for_timeout(500)
        R['resumed_after_visible'] = await pg.evaluate('__vne.phase') > a
        await pg.click('[data-tab="servers"]'); a = await pg.evaluate('__vne.phase'); await pg.wait_for_timeout(700)
        R['other_tab_render_stopped'] = abs(await pg.evaluate('__vne.phase') - a) < 1e-6
        R['errors'] = errs
        await pg.close()

        # 7. Адаптивность: Android (телефоны, планшет) и Windows
        R['responsive'] = {}
        for name, w, h, dpr in [('android_360x780', 360, 780, 3), ('android_412x915', 412, 915, 2.6), ('tablet_800x1280', 800, 1280, 2),
                                ('windows_1366x768', 1366, 768, 1), ('windows_1920x1080', 1920, 1080, 1.25), ('ref_543x724', 543, 724, 2)]:
            pg, errs = await page(b, w, h, dpr)
            info = await pg.evaluate('''(()=>{const sw=document.documentElement.scrollWidth, vw=innerWidth;
              const nav=document.querySelector('nav').getBoundingClientRect();
              const small=[...document.querySelectorAll('button')].filter(e=>e.offsetParent&&e.getBoundingClientRect().height<44).map(e=>e.id||e.className||e.textContent.trim().slice(0,12));
              const r=document.getElementById('ring').getBoundingClientRect();
              return {h_overflow: sw>vw, nav_inside: nav.left>=0&&nav.right<=vw&&nav.bottom<=innerHeight, small_targets: small,
                      ring_px: Math.round(r.width/1.5), home_scroll_needed: document.getElementById('scroll').scrollHeight>document.getElementById('scroll').clientHeight}})()''')
            await pg.screenshot(path=f'{OUT}/{name}.png')
            for tab in ('servers', 'split', 'diag'):
                await pg.click(f'[data-tab="{tab}"]'); await pg.wait_for_timeout(150)
                await pg.screenshot(path=f'{OUT}/{name}_{tab}.png')
            info['errors'] = errs
            R['responsive'][name] = info
            await pg.close()
        await b.close()
    print(json.dumps(R, ensure_ascii=False, indent=1))
    json.dump(R, open(f'{OUT}/report.json', 'w'), ensure_ascii=False, indent=1)

asyncio.run(main())
