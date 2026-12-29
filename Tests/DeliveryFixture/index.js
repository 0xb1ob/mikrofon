const {app, BrowserWindow} = require('electron');
const {execFile} = require('node:child_process');
const {promisify} = require('node:util');
const fs = require('node:fs');
const path = require('node:path');
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
app.setPath('userData', path.join(__dirname,'profile'));
function payload(kind) {
    if (kind === 'long') return "Eighteen letters… 🌏 日曜日. ".repeat(28).trim();
    if (kind === 'multiline' || kind === 'richlines') return "Send the draft.\n\nCheck the date.\nNext step.";
    if (kind === 'consecutive') return "First.\nSecond.\nThird.";
    if (kind === 'nested-lines') return "First.\nSecond.";
    if (kind === 'short') return "Y";
    return "Mikrofon 🌍 — café";
}
app.whenReady().then(async () => {
    const window = new BrowserWindow({width: 460, height: 170, title: 'Mikrofon paste test',
        webPreferences: {sandbox: true, contextIsolation: true}});
    await window.loadFile(path.join(__dirname, 'editor.html'));
    window.show();
    window.focus();
    await wait(250);
    const cases = process.argv.slice(2);
    let failures = 0;
    for (const kind of (cases.length ? cases : ['rich', 'plain', 'nested', 'textarea', 'replace', 'short', 'long', 'multiline', 'richlines', 'consecutive', 'nested-lines', 'ignore', 'password', 'changed', 'moved'])) {
        if (!window.isFocused()) throw Error("Test editor lost focus. Aborting.");
        const run = code => window.webContents.executeJavaScript(code);
        await run('setup('+JSON.stringify(kind)+')');
        await wait(100);
        const log = path.join(__dirname, 'delivery.log');
        fs.writeFileSync(log,'');
        const needsMove = ['changed', 'moved'].includes(kind);
        for (const file of ['ready','moved']) fs.rmSync(path.join(__dirname, file), {force: true});
        const job = promisify(execFile)('/usr/bin/open', ['-ngW', '--stdout', log, path.join(__dirname, 'Mikrofon.app'),
            '--args', String(process.pid), kind]);
        if (needsMove) {
            for (let i=0;i<150 && !fs.existsSync(path.join(__dirname, 'ready'));i++) await wait(10);
            if (!fs.existsSync(path.join(__dirname, 'ready'))) throw Error("No captured field");
            await run('changeFocus('+JSON.stringify(kind)+')');
            await wait(60);
            fs.writeFileSync(path.join(__dirname, 'moved'), '');
        }
        await job;
        const result = fs.readFileSync(log, 'utf8').trim();
        console.log(kind, result);
        if (result.includes('Skipped') || result.includes('needs Accessibility') || result.includes('cancelled')) {
            throw Error("Fixture unavailable");
        }
        if (!window.isFocused()) throw Error("Focus changed during the test. Stopping to avoid interfering with other apps.");
        const actual = await run('outcome()');
        const inserted = !needsMove && kind !== 'ignore' && kind !== 'password';
        const text = payload(kind);
        const wanted = kind === 'moved' ? 'Remain' : !inserted ? '' : kind === 'replace' ? 'Start '+text+' end' : text;
        const ok = actual.text === wanted && !actual.other && actual.pastes === 0 && actual.submitKeys === 0
            && (inserted ? actual.inputs >= 1 : actual.inputs === 0) && result.includes('unchanged=true')
            && result.includes(inserted ? 'outcome=Inserted' : kind === 'password' || needsMove ? 'outcome=No active field' : 'outcome=Insertion unconfirmed');
        console.log('  paste events:', actual.pastes, 'input events:', actual.inputs, 'text correct:', actual.text === wanted,
            ok ? 'PASS' : 'FAIL');
        if (!ok) { console.log('  lengths',actual.text.length,wanted.length, 'mismatch at', [...wanted].findIndex((c,i)=>c!==[...actual.text][i])); failures++; }
    }
    app.exit(failures ? 1 : 0);
}).catch(error => { console.error(error.message); app.exit(2); });
