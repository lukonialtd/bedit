#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d /tmp/bedit-ide-mixed.XXXXXX)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

git -C "$ROOT" archive 5a27fe7aa9782e542df8c1cc345dc4cb1f23370e | tar -x -C "$TMP"
cargo build --locked --manifest-path "$TMP/Cargo.toml" --target-dir "$TMP/old-target" --bin bvi-rust --bin bedit-rust >/dev/null
cargo build --locked --manifest-path "$ROOT/Cargo.toml" --bin bedit-ide >/dev/null

OLD_BVI="$TMP/old-target/debug/bvi-rust" \
OLD_BEDIT="$TMP/old-target/debug/bedit-rust" \
CURRENT_IDE="$ROOT/target/debug/bedit-ide" \
MIXED_ROOT="$TMP/matrix" \
python3 - <<'PY'
import base64, json, os, pathlib, subprocess

matrix = pathlib.Path(os.environ['MIXED_ROOT'])
old_bvi = os.environ['OLD_BVI']
old_bedit = os.environ['OLD_BEDIT']
current_ide = os.environ['CURRENT_IDE']

def fixture(name):
    root = matrix / name
    (root / 'home').mkdir(parents=True)
    (root / 'work').mkdir()
    path = root / 'work' / 'file.txt'
    path.write_bytes(b'base\n')
    return root, path

def content(value):
    return {'encoding': 'base64', 'data': base64.b64encode(value).decode()}

class Agent:
    def __init__(self, root, stage=None):
        env = os.environ.copy()
        env.update(HOME=str(root / 'home'), BEDIT_HOME=str(root / 'repo'))
        self.marker = root / 'ide.marker'
        self.release = root / 'ide.continue'
        self.marker.unlink(missing_ok=True); self.release.unlink(missing_ok=True)
        if stage:
            env.update(BEDIT_TESTING='1', BEDIT_TEST_IDE_STAGE=stage,
                       BEDIT_TEST_IDE_STAGE_MARKER=str(self.marker),
                       BEDIT_TEST_IDE_STAGE_CONTINUE=str(self.release))
        self.p = subprocess.Popen([current_ide], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                  text=True, env=env)
        self.call('hello', 'hello', {'versions':[1], 'client':'vscode'})
    def send(self, ident, method, params):
        self.p.stdin.write(json.dumps({'v':1,'id':ident,'method':method,'params':params})+'\n')
        self.p.stdin.flush()
    def response(self): return json.loads(self.p.stdout.readline())
    def call(self, ident, method, params):
        self.send(ident, method, params); result=self.response(); assert result['ok'], result; return result
    def save(self, path, before, after, save_id, wait=True):
        self.call('track-'+save_id, 'track_existing', {'path':str(path),'content':content(before)})
        self.call('prepare-'+save_id, 'prepare_save', {'path':str(path),'content':content(before)})
        self.send('save-'+save_id, 'successful_save', {'path':str(path),'save_id':save_id,'content':content(after)})
        return self.response() if wait else None
    def wait_stage(self):
        while not self.marker.exists():
            assert self.p.poll() is None
    def stop(self, kill=False):
        if kill: self.p.kill()
        else: self.p.terminate()
        self.p.wait()

def old_publish(root, path, value, crash=False):
    editor = root / ('crash-editor' if crash else 'editor')
    body = '#!/bin/sh\nfor target do :; done\nprintf %s > "$target"\n' % repr(value.decode())
    if crash: body += 'kill -KILL "$PPID"\n'
    editor.write_text(body); editor.chmod(0o700)
    env=os.environ.copy(); env.update(HOME=str(root/'home'), BEDIT_HOME=str(root/'repo'),
                                     BEDIT_EDITOR=str(editor), BEDIT_SPLASH_MS='0')
    result=subprocess.run([old_bvi, str(path)], env=env, stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL)
    if crash: assert result.returncode != 0
    else: assert result.returncode == 0

def history(root, path):
    agent=Agent(root); rows=agent.call('history','history',{'path':str(path)})['result']; agent.stop()
    sequence=[row['revision'] for row in rows]
    assert sequence == list(range(1,len(rows)+1)), sequence
    env=os.environ.copy(); env.update(HOME=str(root/'home'), BEDIT_HOME=str(root/'repo'))
    for revision in sequence:
        assert subprocess.run([old_bedit,'-gbd',str(path),str(revision)],env=env,
                              stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL).returncode == 0
    return [(row['revision'],row['editor']) for row in rows]

# A: baseline writer allocates first.
root,path=fixture('old-first'); old_publish(root,path,b'old-a\n')
a=Agent(root); a.save(path,b'old-a\n',b'ide-a\n','a'); a.stop()
assert history(root,path)==[(1,'vi'),(2,'vscode')]

# B: IDE reservation survives death while the baseline writer allocates next.
root,path=fixture('reservation-first'); a=Agent(root,'after-reservation')
a.save(path,b'base\n',b'ide-b\n','b',wait=False); a.wait_stage();
editor=root/'editor-b'; editor.write_text('#!/bin/sh\nfor t do :; done\nprintf "old-b\\n" > "$t"\n'); editor.chmod(0o700)
old_env=os.environ.copy(); old_env.update(HOME=str(root/'home'),BEDIT_HOME=str(root/'repo'),BEDIT_EDITOR=str(editor),BEDIT_SPLASH_MS='0')
old=subprocess.Popen([old_bvi,str(path)],env=old_env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
a.stop(kill=True); assert old.wait()==0
r=Agent(root); r.save(path,b'base\n',b'ide-b\n','b'); r.stop()
assert history(root,path)==[(1,'vscode'),(2,'vi')]

# C: partial IDE artifacts coexist with a waiting baseline writer and recover.
root,path=fixture('partial-first'); a=Agent(root,'after-diff')
a.save(path,b'base\n',b'ide-c\n','c',wait=False); a.wait_stage()
old_env=os.environ.copy(); editor=root/'editor-c'; editor.write_text('#!/bin/sh\nfor t do :; done\nprintf "old-c\\n" > "$t"\n'); editor.chmod(0o700)
old_env.update(HOME=str(root/'home'),BEDIT_HOME=str(root/'repo'),BEDIT_EDITOR=str(editor),BEDIT_SPLASH_MS='0')
old=subprocess.Popen([old_bvi,str(path)],env=old_env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
a.stop(kill=True); assert old.wait()==0
r=Agent(root); r.save(path,b'base\n',b'ide-c\n','c'); r.stop()
assert history(root,path)==[(1,'vscode'),(2,'vi')]

# D: repeated concurrent IDE reservations and baseline publications.
root,path=fixture('repeated'); before=b'base\n'
for index in range(3):
    ide_value=f'ide-{index}\n'.encode(); old_value=f'old-{index}\n'.encode()
    a=Agent(root,'after-reservation'); a.save(path,before,ide_value,f'd-{index}',wait=False); a.wait_stage()
    editor=root/f'editor-{index}'; editor.write_text(f'#!/bin/sh\nfor t do :; done\nprintf "old-{index}\\n" > "$t"\n'); editor.chmod(0o700)
    env=os.environ.copy(); env.update(HOME=str(root/'home'),BEDIT_HOME=str(root/'repo'),BEDIT_EDITOR=str(editor),BEDIT_SPLASH_MS='0')
    old=subprocess.Popen([old_bvi,str(path)],env=env,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    a.release.write_text('continue\n'); assert a.response()['ok']; a.stop(); assert old.wait()==0
    before=old_value
assert history(root,path)==[(1,'vscode'),(2,'vi'),(3,'vscode'),(4,'vi'),(5,'vscode'),(6,'vi')]

# E: baseline writer death creates no record; its retry and current IDE remain usable.
root,path=fixture('old-crash'); old_publish(root,path,b'old-crashed\n',crash=True)
old_publish(root,path,b'old-retry\n'); a=Agent(root); a.save(path,b'old-retry\n',b'ide-e\n','e'); a.stop()
assert history(root,path)==[(1,'vi'),(2,'vscode')]

print('A [1:vi,2:vscode]')
print('B [1:vscode,2:vi]')
print('C [1:vscode,2:vi]')
print('D [1:vscode,2:vi,3:vscode,4:vi,5:vscode,6:vi]')
print('E [1:vi,2:vscode]')
PY

echo '[ide-mixed-version] complete'
