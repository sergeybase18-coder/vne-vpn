import sys, asyncio
from playwright.async_api import async_playwright
URL='file:///home/claude/vpn/prototype/web/index.html'
async def main(w,h,out,wait=1500,dpr=1):
    async with async_playwright() as p:
        b=await p.chromium.launch(executable_path='/usr/bin/google-chrome',args=['--use-angle=swiftshader','--enable-unsafe-swiftshader','--ignore-gpu-blocklist'])
        pg=await b.new_page(viewport={'width':w,'height':h},device_scale_factor=dpr)
        logs=[]; pg.on('console',lambda m:logs.append(m.text)); pg.on('pageerror',lambda e:logs.append('ERR '+str(e)))
        await pg.goto(URL); await pg.wait_for_timeout(wait)
        await pg.screenshot(path=out)
        print(await pg.evaluate('JSON.stringify({ph:__vne.phase,fps:__vne.fps,rt:__vne.rt})'))
        print('\n'.join(logs[:20]))
        await b.close()
w,h,out=int(sys.argv[1]),int(sys.argv[2]),sys.argv[3]
asyncio.run(main(w,h,out,int(sys.argv[4]) if len(sys.argv)>4 else 1500, float(sys.argv[5]) if len(sys.argv)>5 else 1))
