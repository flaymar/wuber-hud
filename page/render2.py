from playwright.sync_api import sync_playwright
with sync_playwright() as p:
    b=p.chromium.launch(executable_path='/usr/bin/google-chrome',args=['--allow-file-access-from-files']);g=b.new_page(viewport={'width':1672,'height':1000});g.goto('file:///tmp/page/comp.html');g.wait_for_timeout(500)
    for s in g.query_selector_all('section'): s.screenshot(path=f"wuber-hud-{s.get_attribute('id')}.png",omit_background=True)
