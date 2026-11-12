// Drive LuCI in Chromium (Playwright): log in, open Network -> Wireless,
// check the menu entry, change the settings and Save & Apply. Also opens
// the wan interface's form (proto mi10lte) and checks its APN field.
// Usage: node luci.js <base-url> <out-dir>   (run by run-vm.py)
const { chromium } = require('playwright');
const [base, out] = process.argv.slice(2);

(async () => {
  const b = await chromium.launch();
  const pg = await b.newPage({ viewport: { width: 1100, height: 900 } });
  const errors = [];
  pg.on('pageerror', e => errors.push(String(e)));
  await pg.goto(base + '/cgi-bin/luci/', { timeout: 60000 });
  await pg.fill('input[name=luci_username]', 'root');
  await pg.click('button.cbi-button-positive, button[type=submit], input[type=submit]');
  await pg.waitForLoadState('networkidle');

  // mobile data form
  await pg.goto(base + '/cgi-bin/luci/admin/network/network', { timeout: 60000 });
  await pg.waitForSelector('.cbi-section', { timeout: 30000 });
  const edit = pg.locator('tr[data-sid="wan"] .cbi-button-edit, #cbi-network-wan .cbi-button-edit');
  if (await edit.count()) {
    await edit.first().click();
    await pg.waitForSelector('input[id$="wan.apn"]', { timeout: 15000 });
    console.log('WAN_FORM=APN');
    await pg.screenshot({ path: out + '/luci-wan.png', fullPage: true });
    await pg.keyboard.press('Escape');
  }

  // Wi-Fi page
  await pg.goto(base + '/cgi-bin/luci/admin/network/mi10-wifi', { timeout: 60000 });
  await pg.waitForSelector('input[id$="ap.ssid"]', { timeout: 30000 });
  const menu = await pg.locator('a[href$="admin/network/mi10-wifi"]').allInnerTexts();
  console.log('MENU=' + menu.join(','));
  await pg.screenshot({ path: out + '/luci-wireless.png', fullPage: true });
  await pg.fill('input[id$="ap.ssid"]', 'Test Net');
  await pg.selectOption('select[id$="ap.band"]', '5g');
  await pg.waitForTimeout(500);
  await pg.selectOption('select[id$="ap.channel_5g"]', '44');
  await pg.locator('.cbi-page-actions').getByText('Save & Apply', { exact: true }).first().click();
  await pg.waitForTimeout(15000);
  console.log('SAVED');
  if (errors.length) console.log('PAGE_ERRORS=' + JSON.stringify(errors));
  await b.close();
})().catch(e => { console.log('FAIL ' + e.message); process.exit(1); });
