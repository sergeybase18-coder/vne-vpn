import sys, asyncio
from playwright.async_api import async_playwright
URL='file:///home/claude/vpn/prototype/web/index.html'
async def main(out, phases):
    async with async_playwright() as p:
        b=await p.chromium.launch(executable_path='/usr/bin/google-chrome',args=['--use-angle=swiftshader','--enable-unsafe-swiftshader','--ignore-gpu-blocklist'])
        pg=await b.new_page(viewport={'width':543,'height':724},device_scale_factor=2)
        await pg.goto(URL); await pg.wait_for_timeout(200)
        await pg.evaluate('__vne.timeScale=0')
        for i,ph in enumerate(phases):
            await pg.evaluate(f'(()=>{{window.__vne_setPhase&&__vne_setPhase({ph})}})()')
            await pg.wait_for_timeout(250)
            el=await pg.query_selector('#stage')
            bb=await el.bounding_box()
            await pg.screenshot(path=f'{out}_{i}.png',clip={'x':bb['x']-30,'y':bb['y']-25,'width':bb['width']+60,'height':bb['height']+50})
        await b.close()
asyncio.run(main(sys.argv[1],[float(x) for x in sys.argv[2:]]))
