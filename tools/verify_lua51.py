import json
import pathlib
import re
import struct
import sys
import zipfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
LUA_PATH = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else (ROOT / 'src' / 'liberty_radar.lua')
ZIP_PATH = pathlib.Path(sys.argv[2]) if len(sys.argv) > 2 else None

src = LUA_PATH.read_text('utf-8')
raw = LUA_PATH.read_bytes()
errors = []

if raw.startswith(b'\xef\xbb\xbf'):
    errors.append('UTF-8 BOM present')
if b'\x00' in raw:
    errors.append('NUL byte present')
if b'\x1b' in raw:
    errors.append('ESC/bytecode byte present')
first_line = src.splitlines()[0]
if first_line != '-- HD2-Addon: mods/libertyradar/radar':
    errors.append(f'Bad header line: {first_line!r}')

KEYWORDS = {
    'and', 'break', 'do', 'else', 'elseif', 'end', 'false', 'for', 'function', 'if',
    'in', 'local', 'nil', 'not', 'or', 'repeat', 'return', 'then', 'true', 'until', 'while',
}
tokens = []
i, n, line = 0, len(src), 1
while i < n:
    ch = src[i]
    if ch in ' \t\r':
        i += 1
    elif ch == '\n':
        line += 1
        i += 1
    elif src[i:i + 2] == '--':
        if src[i:i + 4] == '--[[':
            end = src.find(']]', i + 4)
            if end == -1:
                errors.append(f'L{line}: unclosed block comment')
                break
            line += src[i:end + 2].count('\n')
            i = end + 2
        else:
            nl = src.find('\n', i)
            i = n if nl == -1 else nl
    elif ch in ("'", '"'):
        q, start_l = ch, line
        i += 1
        buf = []
        while i < n and src[i] != q:
            if src[i] == '\\':
                buf.append(src[i:i + 2])
                i += 2
            elif src[i] == '\n':
                errors.append(f'L{start_l}: unclosed string')
                break
            else:
                buf.append(src[i])
                i += 1
        if i < n and src[i] == q:
            i += 1
        tokens.append(('STR', ''.join(buf), start_l))
    elif ch.isdigit() or (ch == '.' and i + 1 < n and src[i + 1].isdigit()):
        m = re.match(r'(?:0[xX][0-9a-fA-F]+|\d+(?:\.\d+)?(?:[eE][+-]?\d+)?)', src[i:])
        tokens.append(('NUM', m.group(0), line))
        i += len(m.group(0))
    elif ch.isalpha() or ch == '_':
        m = re.match(r'[A-Za-z_][A-Za-z0-9_]*', src[i:])
        w = m.group(0)
        tokens.append(('KW' if w in KEYWORDS else 'ID', w, line))
        i += len(w)
    elif src[i:i + 3] == '...':
        tokens.append(('OP', '...', line))
        i += 3
    elif src[i:i + 2] in ('==', '~=', '<=', '>=', '..', '//', '::'):
        op = src[i:i + 2]
        if op in ('//', '::'):
            errors.append(f'L{line}: Lua 5.2+ operator {op}')
        tokens.append(('OP', op, line))
        i += 2
    else:
        if ch in '&|~' and src[i:i + 2] != '~=':
            errors.append(f'L{line}: Lua 5.3 bitwise operator {ch}')
        tokens.append(('SYM', ch, line))
        i += 1

stack = []
top_locals = 0
max_fn_locals = 0
idx = 0
while idx < len(tokens):
    tt, tv, tl = tokens[idx]
    if tt == 'KW' and tv == 'local':
        cnt = 1
        if idx + 1 < len(tokens) and tokens[idx + 1][1] != 'function':
            j = idx + 2
            while j < len(tokens) and tokens[j][1] == ',':
                cnt += 1
                j += 2
        fn_idx = None
        for k in range(len(stack) - 1, -1, -1):
            if stack[k][0] == 'function':
                fn_idx = k
                break
        if fn_idx is None:
            top_locals += cnt
        else:
            stack[fn_idx][3] += cnt
            if stack[fn_idx][3] > max_fn_locals:
                max_fn_locals = stack[fn_idx][3]
    elif tt == 'KW' and tv == 'function':
        j = idx + 1
        while j < len(tokens) and tokens[j][1] != '(':
            j += 1
        is_va = False
        if j < len(tokens):
            j += 1
            while j < len(tokens) and tokens[j][1] != ')':
                if tokens[j][1] == '...':
                    is_va = True
                j += 1
        stack.append(['function', tl, is_va, 0])
    elif tt == 'KW' and tv in ('if', 'for', 'while', 'repeat'):
        stack.append([tv, tl, False, 0])
    elif tt == 'KW' and tv == 'do':
        if stack and stack[-1][0] in ('for', 'while') and len(stack[-1]) == 4:
            stack[-1].append('has_do')
        else:
            stack.append(['do', tl, False, 0])
    elif tt == 'KW' and tv == 'until':
        if not stack or stack[-1][0] != 'repeat':
            errors.append(f'L{tl}: unmatched until')
        else:
            stack.pop()
    elif tt == 'KW' and tv == 'end':
        if not stack or stack[-1][0] == 'repeat':
            errors.append(f'L{tl}: unmatched end')
        else:
            stack.pop()
    elif tt == 'SYM' and tv in '([{':
        stack.append([tv, tl, False, 0])
    elif tt == 'SYM' and tv in ')]}':
        expect = {')': '(', ']': '[', '}': '{'}[tv]
        if not stack or stack[-1][0] != expect:
            errors.append(f'L{tl}: unmatched {tv} (top={stack[-1] if stack else None})')
        else:
            stack.pop()
    elif tt == 'OP' and tv == '...':
        prev = tokens[idx - 1][1] if idx > 0 else ''
        nxt = tokens[idx + 1][1] if idx + 1 < len(tokens) else ''
        if not (prev in ('(', ',') and nxt == ')'):
            fn = None
            for k in range(len(stack) - 1, -1, -1):
                if stack[k][0] == 'function':
                    fn = stack[k]
                    break
            if fn is not None and not fn[2]:
                errors.append(f'L{tl}: Lua 5.1 illegal vararg ... inside non-vararg function at L{fn[1]}')
    elif tt == 'ID' and tv in ('ffi', 'goto'):
        errors.append(f'L{tl}: forbidden identifier {tv}')
    idx += 1

if stack:
    errors.append(f'Unclosed blocks at EOF: {stack}')
if top_locals >= 190:
    errors.append(f'Top-level local count too high for Lua 5.1: {top_locals}/200')

for m in re.finditer(r"'([0-9a-fA-F]{14,18})'", src):
    h = m.group(1)
    if len(h) != 16:
        errors.append(f'Non-16-char hex hash: {h!r}')

print(f'Lines: {len(src.splitlines())}, Bytes: {len(raw)}, TopLocals: {top_locals}/200, MaxFnLocals: {max_fn_locals}/200')

if ZIP_PATH is not None:
    with zipfile.ZipFile(ZIP_PATH, 'r') as zf:
        names = sorted(zf.namelist())
        expect_names = [
            'Addon/9ba626afa44a3aa3.patch_0',
            'Addon/9ba626afa44a3aa3.patch_0.gpu_resources',
            'Addon/9ba626afa44a3aa3.patch_0.stream',
            'manifest.json',
        ]
        if names != expect_names:
            errors.append(f'Unexpected zip entries: {names}')
        manifest = json.loads(zf.read('manifest.json').decode('utf-8'))
        patch = zf.read('Addon/9ba626afa44a3aa3.patch_0')
        magic, ver, cnt = struct.unpack_from('<III', patch, 0)
        if magic != 0xF0000011 or cnt != 1:
            errors.append(f'Bad patch header: magic={magic:#x} cnt={cnt}')
        name_h, typ, off, *_rest = struct.unpack_from('<7Q6I', patch, 104)
        size = _rest[4]
        body = patch[off:off + size]
        ln, bver = struct.unpack_from('<II', body, 0)
        extracted = body[8:8 + ln]
        if extracted != raw:
            errors.append(f'Round-trip mismatch: raw={len(raw)}B extracted={len(extracted)}B')
        print(f'Manifest Guid: {manifest.get("Guid")}, Name: {manifest.get("Name")}')
        print(f'Patch resource hash: {name_h:016x}, payload: {ln}B (exact match: {extracted == raw})')

if errors:
    print('ERRORS:')
    for e in errors:
        print('  -', e)
    raise SystemExit(1)
print('ALL CHECKS PASSED!')
