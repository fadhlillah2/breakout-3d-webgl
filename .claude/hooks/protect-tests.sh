#!/usr/bin/env bash
# protect-tests.sh - hook PreToolUse: blokir perubahan berkas test saat fase fix (baris pertama .claude/sdlc-phase berisi "fix"), menurut pola bawaan ditambah glob di .claude/test-paths bila ada; pasang di .claude/hooks/ project.
# Cakupan: tool edit berkas lewat file_path, dan Bash atau Monitor yang menulis atau menghapus lewat redirect, sed -i, tee/patch/dd of=, rm/rmdir/unlink/shred/truncate, mv, tujuan cp/ln/install/rsync, chmod/chown/touch (mode berawalan - juga), git checkout|restore|switch (termasuk --orphan)|reset --hard|stash (-u/--all)|clean (isi direktori)|rm|mv, termasuk di dalam bash -c/eval, mengikuti cwd, cd, $PWD, symlink, dan sambungan baris; perintah yang punya lebih dari 64 kemungkinan direktori kerja atau menghabiskan anggaran analisis (bersama lintas rekursi) ditahan; ekstraksi seluruh-string versi sebelumnya ikut dipakai sehingga hook tidak lebih longgar darinya, plus marker .claude/sdlc-phase dan berkas pemiliknya .git/sdlc-phase.pid; direktori yang dihapus atau dipindah diperiksa isinya di filesystem; tidak mencakup interpreter (python -c, node -e), alias shell/git, path hasil substitusi, sebagian bentuk cd (antara lain cd berargumen variabel (D=x; cd $D), cd - atau cd "$OLDPWD", eval berkutip yang hanya berisi cd, cd yang bukan perintah pertama di badan if/for/while/case, cd di latar (cd x &), atau di backtick tanpa kutip), isi trap, apostrof di komentar bila ada # di dalam kutip atau komentar itu menutup isi bash -c, atau patch tanpa nama berkas; direktori dependensi (node_modules, .venv, site-packages) tidak di-walk; log keputusan .claude/sdlc-hook.log seperti release-gate (log atau direktori .claude-nya berupa symlink atau di luar repo dilewati, 0600, allow hanya nama tool, target string JSON); prasyarat python3; lapis kedua tetap verifikator play test.
PROJ="${CLAUDE_PROJECT_DIR:-$PWD}"
# Marker fase, log, dan pelindung marker hidup di toplevel repo tempat sdlc-run.sh menulisnya: sesi di subdirektori atau sub-project bersarang membaca marker yang sama; di luar git = CLAUDE_PROJECT_DIR.
TOP=$(git -C "$PROJ" rev-parse --show-toplevel 2>/dev/null) && [ -n "$TOP" ] || TOP=$PROJ
PHASE_FILE="$TOP/.claude/sdlc-phase"
[ -f "$PHASE_FILE" ] || exit 0
# Marker dibuka sekali: status read diabaikan (gagal juga pada berkas kosong atau tanpa newline); pembukaan yang gagal menahan aksi, kecuali marker baru saja dihapus.
FASE=; { IFS= read -r FASE || :; } <"$PHASE_FILE" || { [ -f "$PHASE_FILE" ] || exit 0; echo "protect-tests: marker fase $PHASE_FILE tak terbaca - aksi ditahan; laporkan ke pemanggilmu (user bila kamu sesi utama)." >&2; exit 2; }
[ "$FASE" = "fix" ] || exit 0
IN=$(cat)
# Badan python dibaca lewat heredoc di luar $(...): bash 3.2 (/bin/bash macOS) salah mengurai kutip di heredoc yang ada di dalam substitusi perintah.
SCRIPT=; IFS= read -r -d '' SCRIPT <<'PY' || true
import sys, json, re, os, fnmatch, functools, glob, shlex, subprocess, datetime
root = sys.argv[1].rstrip('/') + '/'
proj = sys.argv[2].rstrip('/') if len(sys.argv) > 2 and sys.argv[2] else root.rstrip('/')
d = json.load(sys.stdin)
tool = d.get('tool_name', ''); ti = d.get('tool_input') or {}
BASE = d.get('cwd') or root
# Pola berkas test: direktori test/tests/__tests__/spec (juga namanya sendiri), *_test.*, *.test.*, *.spec.*, *_spec.*, kata berawalan test_ di mana pun dalam path (berkas maupun direktori; batas awal seperti versi sebelumnya, jadi pkg/{util,test_util}.py juga kena), conftest.py, tests.py, direktori <Nama>Tests/ atau <Nama>.Tests/.
pola = re.compile(r'(^|[^A-Za-z0-9_.-])(test|tests|__tests__|spec)(/|$)|_test\.|\.test\.|\.spec\.|_spec\.|(^|[^A-Za-z0-9_.-])test_|(^|[^A-Za-z0-9_.-])conftest\.py|(^|/)tests\.py$|[A-Za-z0-9]\.?Tests(/|$)')
try:
    PID = os.path.realpath(subprocess.run(['git', '-C', root, 'rev-parse', '--absolute-git-dir'], capture_output=True, text=True, timeout=20).stdout.strip() + '/sdlc-phase.pid')
except Exception:
    PID = ''
# Sesi di sub-project bersarang (punya manifest, CLAUDE.md/AGENTS.md, atau .claude/hooks): path di dalamnya dinilai relatif sub-project, jadi leluhur bernama spec/ atau tests/ tidak mengunci seluruhnya; sesi di direktori biasa (tests/, tests/unit) tetap dinilai relatif toplevel.
SUB = os.path.relpath(os.path.realpath(proj), os.path.realpath(root))
PENANDA = ('.claude/hooks', 'CLAUDE.md', 'AGENTS.md', 'package.json', 'pyproject.toml', 'setup.py', 'setup.cfg', 'go.mod', 'Cargo.toml', 'pom.xml', 'build.gradle', 'build.gradle.kts', 'Gemfile', 'composer.json', 'deno.json', 'mix.exs')
AWAL = SUB + '/' if SUB != '.' and not SUB.startswith('..') and any(os.path.exists(os.path.join(proj, x)) for x in PENANDA) else ''
# Pola test tambahan per project (mis. test.js di akar): .claude/test-paths toplevel (glob relatif toplevel) dan project sesi di subdirektori (relatif project sesi), satu glob per baris dan # komentar seperti protected-paths; tanpa berkas itu hanya pola bawaan.
SUBP = SUB + '/' if SUB != '.' and not SUB.startswith('..') else ''
def daftar(f):
    # Daftar yang ada tapi bukan berkas biasa (FIFO, direktori), tak terbaca, atau berpola rusak (UTF-16, byte non-UTF8 atau BOM di dalam pola) = None, gagal-tertutup lewat RUSAK; BOM di awal baris mana pun dan byte rusak di baris komentar tidak membuang pola lain.
    if not os.path.lexists(f): return []
    try:
        if not os.path.isfile(f): return None
        with open(f, encoding='utf-8', errors='replace') as fh: g = [g for g in (re.sub(r'\s+#.*$', '', l).strip().lstrip('/') for l in (x.lstrip('\ufeff') for x in fh) if not l.lstrip().startswith('#')) if g]
        return None if any('\x00' in x or '\ufffd' in x or '\ufeff' in x for x in g) else g
    except OSError:
        return None
POLA_TOP, POLA_SUB = daftar(root + '.claude/test-paths'), (daftar(proj + '/.claude/test-paths') if SUBP else [])
# Daftar rusak: tiap target tulis di repo (selain docs/sdlc/) dianggap berkas test, sedangkan perintah tanpa target tulis (baca, jalankan test) tetap lolos.
RUSAK = [p for p, x in ((root + '.claude/test-paths', POLA_TOP), (proj + '/.claude/test-paths', POLA_SUB)) if x is None]
POLA_TOP, POLA_SUB = POLA_TOP or [], POLA_SUB or []
PESAN_RUSAK = ('protect-tests: daftar pola test %s ada tetapi bukan berkas biasa, tak terbaca, atau berpola rusak (mis. UTF-16, byte non-UTF8 atau BOM di dalam pola): selama fase fix tiap tulis ke repo selain docs/sdlc/ ditahan, termasuk kode sumber, sampai manusia memperbaikinya di luar sesi; perintah baca dan test tetap jalan. Hentikan langkah tulis dan laporkan path daftar itu sebagai hambatan ke pemanggilmu (user bila kamu sesi utama). ' % ', '.join(RUSAK)) if RUSAK else ''
# Saran perbaiki kode sumber dilepas saat daftar rusak: tulis ke sana pun ditahan.
SARAN = '' if RUSAK else ' Untuk target test, perbaiki kode sumbernya; test yang menurutmu salah dilaporkan ke pemanggilmu (user bila kamu sesi utama), bukan diubah.'
def cocok(r, globs):
    return any(fnmatch.fnmatch(r, g) or fnmatch.fnmatch(r, g.rstrip('/') + '/*') or (g.endswith('/**') and (r == g[:-3] or r.startswith(g[:-3] + '/'))) for g in globs)
def lindung(r, mentah=False):
    # Artefak rantai di docs/sdlc/ (toplevel atau sub-project sesi) dan path di luar repo bukan berkas test; marker fase dan daftar pola test sendiri ikut dijaga selama fix; mode daftar rusak tidak berlaku untuk teks mentah (mentah=True).
    if r is None: return False
    if r in ('.claude/sdlc-phase', '.git/sdlc-phase.pid', '.claude/test-paths') or (SUBP and r == SUBP + '.claude/test-paths'): return True
    r0, rs = r, (r[len(SUBP):] if SUBP and r.startswith(SUBP) else None)
    if AWAL and (r + '/').startswith(AWAL): r = r[len(AWAL):]
    if r.startswith('docs/sdlc/'): return False
    if RUSAK and not mentah and not r0.startswith('/'): return True
    return bool(pola.search(r)) or cocok(r0, POLA_TOP) or (rs is not None and cocok(rs, POLA_SUB))
def saring(s):
    # Rahasia inline (header Authorization, VAR=token/_PAT/_PASS, --token X, "api_key": "x", -u user:pass, -pSANDI, sshpass -p/login -p/--password X, URL kredensial@) tidak boleh mengendap di log hook.
    s = re.sub(r'(?i)((?<![\w-])(?:bearer|basic|token)\s+|(?:authorization|token|api[_-]?key|secret|password|passwd)\s*[:=]\s*(?:(?:bearer|basic|token)\s+)?)\S+', r'\1<REDACTED>', str(s))
    s = re.sub(r'(?i)(--?(?:token|api[-_]?key|password|passwd|secret|auth)[\s=])\S+', r'\1<REDACTED>', s)
    s = re.sub(r'(?i)(\\?"[A-Za-z_]*(?:api[_-]?key|token|secret|password|passwd)[A-Za-z_]*\\?"\s*:\s*)\\?"[^"\\]*\\?"', r'\1"<REDACTED>"', s)
    s = re.sub(r'(?i)(\bcookie:\s*)[^"\']+', r'\1<REDACTED>', s)
    s = re.sub(r'((?:^|\s)(?:-u|-U|--user|--proxy-user)[\s=])\S+', r'\1<REDACTED>', s)
    s = re.sub(r'((?:^|\s)-p)(?=\S)\S+', r'\1<REDACTED>', s)
    s = re.sub(r'//[^\s/@]+@', '//<REDACTED>@', s)
    s = re.sub(r'(?i)(\bsshpass\s+-p\s+|\blogin\b[^;&|]*?\s-p\s+|--password(?:=|\s+))\S+', r'\1<REDACTED>', s)
    # Nilai berbentuk token umum (Anthropic/OpenAI sk-, GitHub, GitLab, Slack, AWS) disaring di mana pun letaknya.
    s = re.sub(r'(?<![\w-])(?:sk-|gh[pousr]_|github_pat_|glpat-|xox[bp]-|AKIA)[\w-]{6,}',
               '<REDACTED>', s)
    # Nilai opsi rahasia berbentuk bebas (gh secret --body/-b, npm _authToken, aws secret_access_key, export VAR=) disaring, juga yang berkutip.
    s = re.sub(r'(?i)((?:--body|_authToken|secret_access_key)[\s=:]+|\bsecret\s+set\b[^;&|]*?\s-b\s*|'
               r'''\bexport\s+(?:-\w+\s+)*[A-Za-z_]\w*=)(?:"[^"]*"|'[^']*'|\S+)''', r'\1<REDACTED>', s)
    return re.sub(r'(?i)\b([A-Za-z_]*(?:TOKEN|KEY|SECRET|PASSWORD|PASSWD|_PAT|_PASS|PASSPHRASE|CREDENTIALS?)[A-Za-z_]*)=\S+', r'\1=<REDACTED>', s)
def catat(putusan, target):
    # Log tidak mengikuti symlink (link ter-track bisa menunjuk rc shell user), dibuat 0600, target jadi string JSON tanpa $ dan backtick mentah; gagal menulis tidak mengubah keputusan.
    try:
        t = json.dumps(' '.join(saring(target).split())[:120] or '-')
        t = t.replace('$', '\\u0024').replace('`', '\\u0060')
        buka = os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW
        c = (root if os.path.isdir(root + '.claude') else proj + '/') + '.claude'
        # Direktori .claude berupa symlink atau yang realpath-nya keluar dari repo (link ter-track di branch kontributor) tidak ditulisi log.
        if os.path.islink(c) or not os.path.realpath(c).startswith(os.path.realpath(root) + '/'):
            return
        fd = os.open(c + '/sdlc-hook.log', buka, 0o600)
        with os.fdopen(fd, 'a', encoding='utf-8') as fh:
            # Log lama bermode lebih longgar (versi sebelumnya membuatnya 0644) ikut dipersempit; filesystem tanpa chmod tetap ditulisi.
            try: os.fchmod(fd, 0o600)
            except OSError: pass
            fh.write('%s %s protect-tests %s %s\n' % (datetime.datetime.now().astimezone().isoformat(timespec='seconds'), putusan, tool or '-', t))
    except Exception:
        pass
ANGGARAN = [200000]
def tahan(kode, sebab):
    catat('block', kode)
    print('protect-tests: perintah ini ' + sebab + ', jadi target tulisnya tak bisa dianalisis - aksi ditahan; pecah jadi beberapa perintah atau pakai path absolut tanpa cd.', file=sys.stderr); sys.exit(2)
def pakai(n):
    # Satu anggaran untuk seluruh analisis lintas rekursi; satu satuan kira-kira 5 mikrodetik, jadi habis sesudah 1-2 detik di luar waktu git dan penelusuran direktori (gagal-tertutup).
    ANGGARAN[0] -= n
    if ANGGARAN[0] < 0: tahan('anggaran', 'punya terlalu banyak cabang atau target untuk dianalisis (mis. cd bersyarat di bash -c bersarang)')
@functools.lru_cache(None)
def bagi(cmd):
    # Hasil: (kata, bersyarat) per segmen; bersyarat = di dalam kurung, atau sesudah &&, ||, |, atau pola case (& ikut terbaca begitu bagi segmen sesudahnya; cd di latar sendiri, sebelum &, tidak dikenali), jadi cd di sana mungkin tak jalan atau tak berbekas.
    # Sambungan baris dilebur; baris baru, backtick, $(, <(, dan >( jadi pemisah perintah; '#' tidak dibuang karena tak bisa dibedakan dari # berkutip: targets() menilai segmen dengan dan tanpa ekor komentarnya.
    c = cmd.replace('\r', '\n').replace('\\\n', ' ').replace('$(', ' ; ( ').replace('<(', ' ; ( ').replace('>(', ' ; ( ').replace('`', ' ; ').replace('\n', ' ; ')
    # Digit fd yang menempel pada operator redirect (2>, 2>&1) diganti spasi supaya tidak terbaca argumen perintah di depannya dan pemisah di depannya tidak menempel ke operator.
    c = re.sub(r'(^|[\s;&|(])\d+(?=[<>])', r'\1 ', c)
    lx = shlex.shlex(c, posix=True, punctuation_chars=';&|()<>'); lx.whitespace_split = True; lx.commenters = ''
    segs, cur, sep, kurung = [], [], '', 0
    for t in lx:
        if t and set(t) <= set(';&|()'):
            cur, sep = [], sep + t
            for ch in t: kurung = max(0, kurung + (ch == '(') - (ch == ')'))
        else:
            if not cur: segs.append((cur, kurung > 0 or not set(sep) <= {';'})); sep = ''
            cur.append(t)
    return segs
def urai(p, base):
    for v, n in (('${PWD}', base), ('$PWD', base), ('${CLAUDE_PROJECT_DIR}', proj), ('$CLAUDE_PROJECT_DIR', proj), ('${HOME}', os.path.expanduser('~')), ('$HOME', os.path.expanduser('~'))):
        p = p.replace(v, n)
    if p == '~+' or p.startswith('~+/'): p = base + p[2:]
    return os.path.expanduser(p)
def rel(p, base=None, asli=True):
    # Path dinormalkan relatif root (path relatif mengikuti cwd hook atau cd di perintah); salinan .claude/worktrees/<id>/ dipetakan ke path project; di luar project = None.
    p = str(p)
    p = urai(p, base or BASE)
    a = os.path.normpath(p if os.path.isabs(p) else os.path.join(base or BASE, p))
    # Symlink ke dalam project dicek lewat path aslinya juga.
    if os.path.islink(a) or not a.startswith(root):
        ra = os.path.realpath(a)
        if ra.startswith(root) or ra == root.rstrip('/'): a = ra
    elif asli:
        # Direktori induk symlink di dalam project: path asli menggantikan hanya bila terlindung, supaya nama tertulis yang terlindung tetap terbaca; sekali saja, karena realpath symlink yang memuat dirinya (tt -> tt/x) tak pernah menetap.
        ra = os.path.realpath(a)
        if ra != a and ra.startswith(root) and lindung(rel(ra, None, False)): a = ra
    if a == root.rstrip('/'): return '.'
    if PID and os.path.realpath(a) == PID: return '.git/sdlc-phase.pid'
    if not a.startswith(root): return None
    r = a[len(root):]
    m = re.match(r'\.claude/worktrees/[^/]+/(.*)$', r)
    return m.group(1) if m else r
DEPENDENSI = {'.git', 'node_modules', '.venv', 'venv', '__pycache__', '.tox', '.mypy_cache', '.pytest_cache', 'site-packages'}
def isi_kena(a):
    # ponytail: direktori dependensi (node_modules, .venv, site-packages, ...) tidak di-walk dan walk dibatasi 200k entri, lewat batas dianggap kena (gagal-tertutup); indeks per direktori bila project sebesar itu.
    if any(c in DEPENDENSI for c in os.path.normpath(a).split(os.sep)): return False
    n = 0
    for dp, dns, fns in os.walk(a):
        dns[:] = [x for x in dns if x not in DEPENDENSI]
        for x in dns + fns:
            n += 1
            if n > 200000 or lindung(rel(os.path.join(dp, x))): return True
    return False
def git_daftar(argv, cwd):
    # Daftar path dari git (relatif toplevel); git yang tak jalan atau keluar bukan 0 = None, dianggap kena (gagal-tertutup).
    pakai(600)
    try:
        top = subprocess.run(['git', '-C', cwd, 'rev-parse', '--show-toplevel'], capture_output=True, text=True, timeout=20).stdout.strip() or root
        # Keluaran git dibaca sebagai teks Inggris berkutip ('Would remove '): locale C dan core.quotePath=true dipaku supaya terjemahan atau setelan user tidak membuat hook gagal-terbuka.
        r = subprocess.run(['git', '-c', 'core.quotePath=true', '-C', cwd] + argv, capture_output=True, text=True, timeout=20, env={**os.environ, 'LC_ALL': 'C', 'LANGUAGE': 'C'})
    except Exception:
        return None
    return (top, r) if r.returncode == 0 else None
def ubah_git(a, untracked=False, ignored=False, cwd=None):
    # checkout/restore/stash tanpa sumber hanya menyentuh berkas yang berubah terhadap index/HEAD (stash -u juga yang untracked, stash --all juga yang di-ignore); pathspec harfiah dimatikan supaya ':/' tetap berarti toplevel.
    g = git_daftar(['--no-literal-pathspecs', 'status', '--porcelain', '--no-renames', '-uall' if untracked else '--untracked-files=no'] + (['--ignored'] if ignored else []) + ['-z', '--', a], cwd or (a if os.path.isdir(a) else root))
    if g is None: return True
    top, r = g
    return any(lindung(rel(os.path.join(top, e[3:]))) for e in r.stdout.split('\0') if len(e) > 3)
def beda_git(ref, base):
    # Pindah branch/reset ke ref lain mengganti tiap berkas yang berbeda antara HEAD dan ref itu (--cached: yang di-stage; --orphan: semua yang tracked); diff.relative user akan menyembunyikan berkas di luar cwd. Kata user berawalan - (switch -- --output=F) tidak diteruskan: git diff akan menulis F.
    if ref.startswith('-') and ref not in ('--orphan', '--cached'): return True
    g = git_daftar(['--no-literal-pathspecs', 'ls-files', '-z', '--full-name', '--', ':/'] if ref == '--orphan' else ['-c', 'diff.relative=false', 'diff', '--name-only', '--no-renames', '-z', 'HEAD', ref, '--'], base)
    if g is None: return True
    top, r = g
    return any(lindung(rel(os.path.join(top, e))) for e in r.stdout.split('\0') if e)
def spec_git(src, glob_opsi, tumpuk, jalur, base):
    # Pathspec ajaib atau glob ditafsirkan git sendiri sebagai satu himpunan: berkas yang isinya berbeda dengan src ('' = index); git rm, src A...B (merge base, bukan pasangan commit), dan src yang tak terurai = semua berkas tracked yang cocok. tumpuk: checkout tidak menghapus berkas yang tak ada di src.
    g = None if src.startswith('-') or '...' in src else git_daftar([*glob_opsi, '-c', 'diff.relative=false', 'diff', '--name-only', '--no-renames', '-z'] + (['--diff-filter=a'] if tumpuk else []) + ([src] if src else []) + ['--', *jalur], base)
    g = g or git_daftar([*glob_opsi, 'ls-files', '-z', '--full-name', '--', *jalur], base)
    if g is None: return True
    top, r = g
    return any(lindung(rel(os.path.join(top, e))) for e in r.stdout.split('\0') if e)
def bersih_git(argv, base, glob_opsi):
    # git clean tanpa -f/-i hanya mencetak daftar (dry-run murni): tidak ada yang dihapus.
    if not any(x in ('--force', '--interactive') or (x.startswith('-') and not x.startswith('--') and ('f' in x[1:] or 'i' in x[1:])) for x in argv): return False
    # Daftar yang akan dihapus diambil dari dry-run dengan opsi seleksi yang sama (-f/-i/-q dibuang).
    arg = []
    for x in argv:
        if x.startswith('-') and not x.startswith('--'):
            f = ''.join(ch for ch in x[1:] if ch not in 'iqn')
            if f: arg.append('-' + f)
        # -f ikut ke dry-run: -ff juga menghapus repo bersarang, dan hanya dry-run ber-ff yang mendaftarnya.
        elif x == '--force': arg.append('-f')
        # --no-dry-run dan awalannya membatalkan -n sehingga hook sendiri menghapus: dibuang di posisi mana pun, sebab -- bisa menjadi nilai -e.
        elif x not in ('--interactive', '--quiet', '--dry-run') and not (len(x) > 5 and '--no-dry-run'.startswith(x)):
            arg.append(x)
    g = git_daftar(glob_opsi + ['clean', '-n'] + arg, base)
    if g is None: return True
    top, r = g
    # Direktori utuh dicetak sebagai satu baris: isinya diperiksa seperti rm -r.
    for l in r.stdout.splitlines():
        if not l.startswith('Would remove '): continue
        n = l[len('Would remove '):]
        # Nama berkutip gaya C (non-ASCII, kutip, backslash, kontrol) diurai balik ke byte aslinya supaya glob terlindung tetap cocok.
        if len(n) > 1 and n[0] == n[-1] == '"': n = os.fsdecode(n[1:-1].encode('utf-8').decode('unicode_escape').encode('latin-1'))
        a = os.path.join(base, n)
        if lindung(rel(a, base)) or (os.path.isdir(a) and isi_kena(a)): return True
    return False
def nonopsi(a, bernilai=()):
    out, i = [], 0
    while i < len(a):
        x = a[i]
        if x == '--': out += a[i + 1:]; break
        if x in bernilai: i += 2; continue
        if not x.startswith('-') or x == '-': out.append(x)
        i += 1
    return out
# Opsi panjang yang menentukan, ditambah saingan awalannya supaya awalan ambigu (reset --m), yang ditolak git sendiri, tidak dilengkapi.
OPSI_GIT = {'checkout': ('--force', '--no-overlay', '--orphan', '--ours', '--conflict'), 'switch': ('--discard-changes', '--detach'), 'restore': ('--source', '--staged', '--worktree'), 'reset': ('--hard', '--merge', '--mixed', '--keep'), 'stash': ('--all', '--include-untracked'), 'clean': ('--force', '--interactive', '--quiet'), 'rm': ('--cached', '--dry-run')}
def lengkap(sub, rr):
    # Git menerima awalan unik opsi panjang (--har = --hard): ditulis lengkap sebelum dinilai, dan -b/-B gabungan checkout (-qb) dipecah supaya nilainya dikenali; kata sesudah -- bukan opsi.
    out = []
    for n, y in enumerate(rr):
        if y == '--': return out + rr[n:]
        if sub == 'checkout' and re.fullmatch('-[^-bB]+[bB]', y): out += [y[:-1], '-' + y[-1]]; continue
        k, sama, nilai = y.partition('=')
        m = [z for z in OPSI_GIT.get(sub, ()) if len(k) > 2 and z.startswith(k)]
        out.append(m[0] + sama + nilai if len(m) == 1 else y)
    return out
def ajaib(p):
    return p.startswith(':') or any(ch in p for ch in '*?[\\')
def urai_glob(p, cmd, base, gb):
    # Glob tanpa kutip yang cocok di disk sudah diekspansi shell sebelum sampai ke git; yang berkutip, ber-escape (juga bila muncul polos di bagian lain), atau tak cocok sampai apa adanya sebagai pathspec. base = cwd shell, gb = direktori git -C; kutip yang tak memuat glob ("$PWD"/*.md) dilepas dulu.
    u = urai(p, base)
    if not ajaib(p): return [u]
    kata = re.split(r'[\s;&|()<>`]+', re.sub(r'''(["'])([^"'*?\[\s]*)\1''', r'\2', cmd))
    polos = kata.count(p) >= sum(seg.count(p) for seg, _ in bagi(cmd)) and "'%s'" % p not in cmd and '"%s"' % p not in cmd
    return [os.path.relpath(x, gb if os.path.isabs(u) else base) for x in glob.glob(os.path.join(base, u))] or [u] if polos else [u]
def salin(r, bernilai, v=''):
    # cp/mv/ln/install/rsync: (sumber, tujuan), termasuk -t DIR, -vtDIR, --target-directory DIR/=DIR dan singkatannya; -t rsync berarti --times.
    t, n, i = None, [], 0
    while i < len(r):
        x = r[i]
        if x == '--':
            n += r[i + 1:]; break
        if x.startswith('--'):
            k, _, val = x.partition('=')
            if len(k) >= 3 and '--target-directory'.startswith(k) and v != 'rsync':
                t = val or (r[i + 1] if i + 1 < len(r) else None); i += 1 if val else 2; continue
            i += 2 if k in bernilai and not val else 1; continue
        if x.startswith('-') and len(x) > 1:
            f = x[1:]
            if 't' in f and v != 'rsync':
                sisa = f[f.index('t') + 1:]
                t = sisa or (r[i + 1] if i + 1 < len(r) else None); i += 1 if sisa else 2; continue
            i += 2 if x in bernilai else 1; continue
        n.append(x); i += 1
    if t: return n, t
    return (n[:-1], n[-1]) if len(n) >= 2 else ([], None)
def di_repo(p):
    if 'GIT_DIR' in os.environ: return True
    p = os.path.realpath(p)
    while not os.path.lexists(os.path.join(p, '.git')):
        if p == os.path.dirname(p): return False
        p = os.path.dirname(p)
    return True
REPO_LAIN = re.search(r'--git-dir|--work-tree|GIT_', str(ti.get('command', '')))
AWALAN_CD = {'if', 'then', 'else', 'elif', 'do', 'while', 'until', '!', '{', 'time', 'command', 'builtin', 'function', 'eval'}
SHELL = {'bash', 'sh', 'zsh', 'dash', 'ksh', 'fish'}
KERJA = SHELL | {'eval', 'sed', 'rm', 'rmdir', 'unlink', 'shred', 'truncate', 'chmod', 'chown', 'chgrp', 'chattr', 'touch', 'tee', 'patch', 'dd', 'cp', 'mv', 'ln', 'install', 'rsync', 'git'}
GAGAL = []
def targets_cd(cmd, base, dalam):
    # Isi eval atau bash -c di segmen cd (sering ekor komentar) yang gagal diurai dilewati: galatnya tidak membatalkan analisis segmen lain, hanya mengaktifkan ekstraksi seluruh-string yang ketat.
    try:
        return targets(cmd, base, dalam)
    except ValueError:
        GAGAL.append(cmd)
        return []
@functools.lru_cache(None)
def targets(cmd, base, dalam=0):
    # (path, jenis, base, sumber): hapus = isi direktori ikut dicek, pulih = hanya berkas yang berubah (path ':/' = seluruh pohon kerja repo, bukan hanya cwd), pulih-spec = himpunan pathspec git (path = sumbernya; akhiran -C = direktori pasti dari git -C, tak dinilai ulang di cwd asli), tujuan = path dan anak barunya, berkas = path itu sendiri.
    if dalam: pakai(1 + len(cmd) // 5)
    # tentu: base tanpa tambahan dari cd bersyarat atau di dalam {}.
    out, basis, tentu, kurawal = [], [base], {base}, 0
    for seg, syarat in bagi(cmd):
        a, i = [], 0
        while i < len(seg):
            x = seg[i]
            if x and set(x) <= set('<>&|'):
                # Duplikasi fd (2>&1, >&2, >&-) bukan berkas.
                if '>' in x and i + 1 < len(seg) and not (x == '>&' and re.fullmatch(r'\d+-?|-', seg[i + 1])): out += [(seg[i + 1], 'berkas', b, ()) for b in basis]
                i += 2; continue
            a.append(x); i += 1
        # Awalan cd: kata kunci, pembungkus berikut opsi -p/--, nama fungsi, dan NAMA=nilai atau NAMA[i]=nilai.
        k = next((n for n, y in enumerate(a) if y not in AWALAN_CD and not re.match(r'[A-Za-z_]\w*(\[[^]]*\])?\+?=', y) and not (n and (y in ('-p', '--') or a[n - 1] == 'function'))), len(a))
        kurawal = max(0, kurawal + a[:k].count('{') - (a[:1] == ['}']))
        asal, pasti, urut = basis, tentu, targets
        if k + 1 < len(a) and os.path.basename(a[k]) in ('cd', 'pushd'):
            m = next((n for n in range(k + 1, len(a)) if not re.fullmatch(r'--|-[LPe@]+', a[n])), k + 1)
            pakai(len(basis)); urut = targets_cd
            # Tujuan sesudah opsi ditambahkan ke bacaan lama (opsi sebagai direktori), supaya tak ada target yang berhenti diperiksa.
            pindah = lambda bs: [os.path.normpath(os.path.join(b, urai(y, b))) for y in dict.fromkeys((a[m], a[k + 1])) for b in bs]
            # cd sesudah kata kunci atau pembungkus, bersyarat, atau di dalam {} (badan fungsi) mungkin tak jalan: base lama ikut dipertahankan.
            tetap = k or a[m].startswith('#')
            basis = list(dict.fromkeys(pindah(basis) + (basis if tetap or syarat or kurawal else [])))
            tentu = set(pindah(tentu)) | (tentu if tetap else set())
            # Tiap cd bersyarat relatif bisa menggandakan base: di atas 64 perintah ditahan, bukan base-nya dibuang (gagal-tertutup).
            if len(basis) > 64: tahan('base>64', 'punya lebih dari 64 kemungkinan direktori kerja (cd bersyarat berantai)')
            # Kata lain di segmen cd polos hanya dinilai bila memuat substitusi berkutip; bentuk berawalan atau beropsi dinilai utuh dari base asal.
            if not k and m == k + 1: a = [y for y in a if ' ; ' in y]
        # Kata berawalan # bisa komentar: segmen dinilai juga tanpa ekornya, supaya kata komentar tak terbaca tujuan atau pathspec.
        n = next((n for n, y in enumerate(a) if y.startswith('#')), None)
        # Kata yang bukan kata kerja tulis atau substitusi berkutip disaring sekali per segmen, bukan per base.
        titik = [(s, j) for s in ([a] if n is None else [a[:n], a]) for j, y in enumerate(s) if ' ; ' in y or os.path.basename(y) in KERJA]
        for base, a, j in [(b, s, j) for b in asal for s, j in titik]:
            x = a[j]; v, r, n0 = os.path.basename(x), a[j + 1:], len(out)
            pakai(1 + len(r) // 100)
            # Teks berkutip yang memuat substitusi ("$(rm x)") diurai sebagai perintah tersendiri.
            if ' ; ' in x and dalam < 3:
                out += targets(x, base, dalam + 1)
            ic = next((k for k, y in enumerate(r) if re.match(r'^-[A-Za-z]*c[A-Za-z]*$', y)), None) if v in SHELL else None
            if ic is not None and ic + 1 < len(r) and dalam < 3:
                out += urut(r[ic + 1], base, dalam + 1)
            elif v == 'eval' and dalam < 3:
                out += urut(' '.join(r), base, dalam + 1)
            elif v == 'sed' and any(y.startswith('--in-place') or (y.startswith('-') and not y.startswith('--') and 'i' in y[1:]) for y in r):
                n = nonopsi(r, ('-e', '-f', '--expression', '--file', '-l', '--line-length'))
                out += [(y, 'berkas', base, ()) for y in (n if any(y in ('-e', '-f', '--expression', '--file') or y.startswith(('--expression=', '--file=')) for y in r) else n[1:])]
            elif v in ('rm', 'rmdir', 'unlink', 'shred', 'truncate'):
                out += [(y, 'hapus', base, ()) for y in nonopsi(r, {'truncate': ('-s', '--size', '-r', '--reference'), 'shred': ('-n', '--iterations', '-s', '--size')}.get(v, ()))]
            elif v in ('chmod', 'chown', 'chgrp', 'chattr'):
                # Mode chmod boleh berawalan '-' (chmod -x f): opsi dikenali dari daftarnya, argumen pertama sisanya adalah mode/pemilik kecuali --reference.
                a2 = [y for y in r if y not in ('-R', '-v', '-c', '-f', '-h', '-H', '-L', '-P', '--recursive', '--verbose', '--changes', '--silent', '--quiet', '--no-dereference', '--dereference', '--preserve-root', '--no-preserve-root') and not y.startswith('--from=')]
                out += [(y, 'berkas', base, ()) for y in (a2 if any(y.startswith('--reference') for y in a2) else a2[1:]) if not y.startswith('--reference')]
            elif v == 'touch':
                out += [(y, 'berkas', base, ()) for y in nonopsi(r, ('-d', '-r', '--reference', '-t'))]
            elif v in ('tee', 'patch'):
                out += [(y, 'berkas', base, ()) for y in nonopsi(r, ('-i', '--input', '-d', '--directory', '-p', '-r', '--reject-file', '-B', '-z', '-D', '-F') if v == 'patch' else ())]
            elif v == 'dd':
                out += [(y[3:], 'berkas', base, ()) for y in r if y.startswith('of=')]
            elif v in ('cp', 'mv', 'ln', 'install', 'rsync'):
                src, dst = salin(r, ('-S', '--suffix', '-m', '--mode', '-o', '--owner', '-g', '--group', '-e', '--rsh', '--exclude', '--include', '--filter', '-f'), v)
                if v == 'mv': out += [(y, 'hapus', base, ()) for y in src]
                if dst: out.append((dst, 'hapus' if v == 'rsync' and any(y.startswith('--delete') for y in r) else 'tujuan', base, tuple(src)))
            elif v == 'git':
                k, gb = 0, base
                while k < len(r) and r[k].startswith('-'):
                    if r[k] == '-C' and k + 1 < len(r): gb = os.path.normpath(os.path.join(gb, urai(r[k + 1], base)))
                    k += 2 if r[k] in ('-C', '-c', '--git-dir', '--work-tree', '--namespace', '--config-env') else 1
                sub = r[k] if k < len(r) else ''; rr, spec = lengkap(sub, r[k + 1:]), None
                glob_opsi = tuple(y for y in r[:k] if re.fullmatch('--(no-literal|literal|glob|noglob|icase)-pathspecs', y))
                opsi = rr[:rr.index('--')] if '--' in rr else rr
                # Huruf sesudah -b/-B/-c/-C/-U adalah nilainya (-bfix = cabang fix), bukan -f.
                paksa = any(re.match(r'--(force|discard-changes)$|-[^-bBcCU]*f', y) for y in opsi)
                if sub in ('checkout', 'switch') and any(y == '--orphan' or (sub == 'switch' and re.match(r'--or[a-z]*=', y)) for y in rr):
                    # --orphan mengosongkan semua berkas tracked: diperiksa seperti menghapus seluruh pohon.
                    out.append(('.', 'hapus', gb, ()))
                    # Di luar cwd, checkout --orphan (beda dari switch) hanya mengubah berkas lewat start-point atau -f.
                    out += [('--orphan', 'ref', gb, ())] if sub == 'switch' else [(y, 'ref', gb, ()) for y in nonopsi(opsi, ('--orphan', '--conflict'))]
                    if paksa: out.append((':/', 'pulih', gb, ()))
                elif sub in ('checkout', 'restore'):
                    pos = nonopsi(rr[:rr.index('--')] if '--' in rr else rr, ('-s', '--source', '-b', '-B', '--orphan', '--conflict'))
                    sumber = any(y in ('-s',) or y.startswith('--source') for y in r[k + 1:]) or (sub == 'checkout' and ('--' in rr and pos or len(pos) >= 2))
                    if sub == 'checkout' and '--' not in rr and len(pos) >= 2: jalur = pos[1:]
                    elif '--' in rr: jalur = rr[rr.index('--') + 1:]
                    else: jalur = pos
                    # checkout <branch> satu argumen (juga <branch> --) = pindah branch: berkas yang berbeda dengan branch itu ikut diganti; nama yang juga path di disk dibaca git sebagai branch bila branch itu ada.
                    ada = len(pos) == 1 and os.path.exists(os.path.join(gb, pos[0]))
                    cabang = sub == 'checkout' and len(pos) == 1 and (not jalur if '--' in rr else not ada or git_daftar(['rev-parse', '-q', '--verify', pos[0] + '^{commit}'], gb) is not None)
                    if cabang:
                        out.append((pos[0], 'ref', gb, ())); jalur = jalur if ada else []
                    out += [(y, 'hapus' if sumber else 'pulih', gb, ()) for y in jalur]
                    # -b/-B gabungan (-fB baru main) membuat start-point terbaca sebagai path.
                    if sub == 'checkout' and paksa and (cabang or not jalur or any(re.match(r'-[^-]*[bB]', y) for y in opsi)): out.append((':/', 'pulih', gb, ()))
                    if sub == 'checkout':
                        # Argumen pertama tanpa -- yang berupa path atau pathspec ajaib bukan sumber.
                        src = pos[0] if pos and ('--' in rr or (len(pos) > 1 and not ajaib(pos[0]) and not os.path.exists(os.path.join(gb, pos[0])))) else ''
                        spec = (src, '--no-overlay' not in opsi, jalur if '--' in rr or src else pos if jalur else [])
                    else:
                        # -sREF, -WsREF, --source=REF, atau nilai di kata berikutnya; --staged tanpa --worktree hanya mengubah index, dan --staged tanpa sumber memakai HEAD.
                        src = next((re.sub(r'^(-[^-s]*s|--source=?)', '', y) or ''.join(opsi[n + 1:n + 2]) for n, y in enumerate(opsi) if re.match(r'-[^-s]*s|--source(=|$)', y)), '')
                        staged, worktree = (any(y == o or re.match('-[^-s]*' + h, y) for y in opsi) for o, h in (('--staged', 'S'), ('--worktree', 'W')))
                        if worktree or not staged: spec = (src or ('HEAD' if staged else ''), False, jalur)
                elif sub in ('switch', 'reset'):
                    ref = next((y for y in nonopsi(rr, ('-c', '-C', '--create', '--force-create')) ), 'HEAD')
                    if sub == 'switch' or any(y in ('--hard', '--merge', '--keep') for y in rr): out.append((ref, 'ref', gb, ()))
                    if (sub == 'reset' and '--hard' in rr) or (sub == 'switch' and paksa): out.append((':/', 'pulih', gb, ()))
                    # reset --merge membuang perubahan yang sudah di-stage, bukan yang belum.
                    if sub == 'reset' and '--merge' in rr: out.append(('--cached', 'ref', gb, ()))
                elif sub == 'stash' and (not rr or rr[0] in ('push', 'save') or rr[0].startswith('-')):
                    # Stash berpathspec pun diperiksa seluruh pohon: pesan, komentar, dan variabel tak bisa dibedakan andal dari pathspec.
                    out.append((':/', 'pulih-a' if any(y in ('-a', '--all') for y in rr) else 'pulih-u' if any(y in ('-u', '--include-untracked') for y in rr) else 'pulih', gb, ()))
                elif sub == 'clean':
                    out.append((' '.join(glob_opsi), 'clean', gb, tuple(rr)))
                elif sub == 'rm':
                    out += [(y, 'hapus', gb, ()) for y in nonopsi(rr)]
                    if not any(re.match(r'--(cached|dry-run)$|-[^-]*n', y) for y in opsi): spec = ('--rm', False, nonopsi(rr))
                elif sub == 'mv':
                    src, dst = salin(rr, ())
                    out += [(y, 'hapus', gb, ()) for y in src] + ([(dst, 'tujuan', gb, tuple(src))] if dst else [])
                if spec and spec[2]:
                    jalur = tuple(z for y in spec[2] for z in urai_glob(y, cmd, base, gb))
                    # Path biasa sudah dinilai di atas, kecuali restore bersumber yang ejaannya tak dikenali di sana (-sREF).
                    if glob_opsi or any(ajaib(y) for y in spec[2]) or (sub == 'restore' and spec[0] and not sumber): out.append((spec[0], 'pulih-spec-C' if gb != base == BASE and not REPO_LAIN else 'pulih-spec', gb, (glob_opsi, spec[1], jalur)))
            pakai(len(out) - n0)
            # Base tambahan yang ada di disk tetapi di luar repo: git di sana gagal tanpa mengubah apa pun, kecuali repo ditunjuk lewat opsi atau env.
            if base not in pasti and not REPO_LAIN: out[n0:] = [z for z in out[n0:] if not (z[1] in ('ref', 'clean') or z[1].startswith('pulih')) or not os.path.isdir(z[2]) or di_repo(z[2])]
    return out
@functools.lru_cache(None)
def kena(t, jenis, base, sumber):
    pakai(6)
    if jenis.startswith('pulih-spec'): return 'git ' + ' '.join(sumber[2]) if spec_git(t, *sumber, base) else None
    # Glob shell di target diekspansi lewat filesystem; yang tidak cocok apa pun dicek apa adanya.
    cands = [t]
    if any(ch in t for ch in '*?['):
        cands = glob.glob(t if os.path.isabs(t) else os.path.join(base, t)) or [t]
    for c in cands:
        if jenis == 'ref':
            if beda_git(c, base): return 'git ' + c
            continue
        if jenis == 'clean':
            if bersih_git(list(sumber), base, c.split()): return 'git clean'
            continue
        if c == ':/' and jenis.startswith('pulih'):
            if lindung(rel('.', base)) or ubah_git(c, jenis != 'pulih', jenis == 'pulih-a', base): return 'git ' + c
            continue
        r = rel(c, base)
        if r is None: continue
        a = os.path.normpath(c if os.path.isabs(c) else os.path.join(base, c))
        if lindung(r): return r
        if jenis in ('pulih-u', 'pulih-a') and ubah_git(a, True, jenis == 'pulih-a'): return r + '/'
        if jenis == 'hapus' and os.path.isdir(a) and isi_kena(a): return r + '/'
        if jenis == 'pulih' and os.path.isdir(a) and ubah_git(a): return r + '/'
        if jenis == 'tujuan' and (os.path.isdir(a) or c.endswith('/')):
            for s in sumber:
                sa = os.path.normpath(s if os.path.isabs(s) else os.path.join(base, s)); anak = os.path.join(a, os.path.basename(sa))
                if lindung(rel(anak)): return rel(anak)
                if os.path.isdir(sa) and os.path.basename(sa.rstrip('/')) not in DEPENDENSI:
                    n = 0
                    for dp, dns, fns in os.walk(sa):
                        dns[:] = [x for x in dns if x not in DEPENDENSI]
                        n += len(dns) + len(fns)
                        if n > 200000: return rel(anak) + '/ (lebih dari 200k entri)'
                        for x in dns + fns:
                            if lindung(rel(os.path.join(anak, os.path.relpath(os.path.join(dp, x), sa)))): return rel(anak) + '/'
    return None
def target_lama(cmd):
    # Ekstraksi versi sebelumnya atas seluruh string (redirect dan tiap kata sesudah kata kerja tulis, termasuk sumber cp) dipakai bersama analisis token supaya hook tidak lebih longgar darinya.
    t = [m.group(1).strip('\'"') for m in re.finditer(r'(?<!&)>{1,2}\s*([^\s&|;]+)', cmd)]
    for verb in ('sed -i', 'tee', 'mv', 'cp', 'rm', 'patch', 'git checkout', 'git restore', 'truncate'):
        for m in re.finditer(r'(^|[;&|]\s*|\s)' + re.escape(verb) + r'\s+([^;&|]*)', cmd):
            w = [x.strip('\'"') for x in m.group(2).split()]
            t += w
    return [x for x in t if x and not x.startswith('-')]
def periksa(cmd):
    # Dicek tiga cara: path dinormalkan relatif cwd, teks apa adanya (pkg/{a,test_b}.py), dan relatif root seperti versi sebelumnya ('./x' dan 'x' tanpa peduli cwd).
    akar = lambda x: re.sub(r'^(\./)+', '', x)
    lama = [x for x in target_lama(cmd) if lindung(rel(x), True) or lindung(x, True) or lindung(akar(x), True)]
    def nilai(c):
        # cd bisa gagal, ada di subshell, atau dibatalkan cd -: tiap target dicek terhadap base hasil cd dan cwd asli; pulih dan clean di cwd asli tanpa repo (.git di leluhur atau GIT_DIR di env) dilewati karena git di sana gagal tanpa mengubah apa pun.
        return [h for h in (kena(*t) or (t[2] != BASE and t[1] != 'pulih-spec-C' and (t[1] != 'clean' and not t[1].startswith('pulih') or di_repo(BASE)) and kena(t[0], t[1], BASE, t[3])) for t in targets(c, BASE)) if h]
    ketat = lambda: [x for x in target_lama(cmd) if lindung(rel(x)) or lindung(x) or lindung(akar(x))]
    try:
        hasil = nilai(cmd)
        return (ketat() if GAGAL else lama) + hasil
    except ValueError:
        # Perintah yang tak bisa diurai shlex: ekstraksi seluruh-string di sini ikut mode daftar rusak (gagal-tertutup), lalu dicoba lagi tanpa komentar (apostrof di sana bukan kutip).
        lama = ketat()
        try:
            return lama + nilai(re.sub(r'(^|[\s;&|()])#[^\r\n]*', r'\1', cmd))
        except ValueError:
            return lama
if tool in ('Bash', 'Monitor'):
    # shlex Python 3.7 tidak memecah pemisah yang menempel pada kata (cat a;./b): urai perintah salah tanpa galat, jadi ditahan.
    if sys.version_info < (3, 8):
        catat('block', 'python<3.8')
        print('protect-tests: butuh python3 3.8 ke atas untuk mengurai perintah shell - aksi ditahan; pembaruan python3 di PATH hook adalah langkah user - laporkan ke pemanggilmu (user bila kamu sesi utama).', file=sys.stderr); sys.exit(2)
    cmd = ti.get('command', '')
    hit = periksa(cmd)
    if hit:
        catat('block', ('rusak:' if RUSAK else '') + ','.join(hit))
        print(PESAN_RUSAK + 'protect-tests: fase fix - perintah shell ini menulis ke atau menyebut target terlindungi (%s), misalnya berkas test, marker fase, PID, atau daftar pola test; path terlindungi yang disebut sesudah kata kerja tulis, mis. sumber cp atau teks skrip sed -i, ikut ditahan.' % saring(', '.join(dict.fromkeys(hit)))[:300] + SARAN, file=sys.stderr); sys.exit(2)
    # Allow tanpa teks perintah: nama program per segmen tak bisa diambil andal (label case, elemen array, baris polos ikut terbaca sebagai program), jadi hanya nama tool.
    catat('allow', '-')
    sys.exit(0)
f = ti.get('file_path') or ti.get('notebook_path') or ''
if f and lindung(rel(f)):
    catat('block', ('rusak:' if RUSAK else '') + rel(f))
    print(PESAN_RUSAK + f'protect-tests: fase fix - target terlindungi ({rel(f)}).' + SARAN, file=sys.stderr); sys.exit(2)
catat('allow', '-')
sys.exit(0)
PY
[ -n "$SCRIPT" ] || { echo 'protect-tests: badan pemeriksa tak terbaca (heredoc gagal, mis. TMPDIR penuh) - aksi ditahan; laporkan ke pemanggilmu (user bila kamu sesi utama).' >&2; exit 2; }
printf '%s' "$IN" | python3 -I -c "$SCRIPT" "$TOP" "$PROJ"
