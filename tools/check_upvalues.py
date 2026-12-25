import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
lua_path = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else (ROOT / 'src' / 'liberty_radar.lua')
src = lua_path.read_text('utf-8')

top_locals = set()
for m in re.finditer(r'^local\s+(?:function\s+)?([A-Za-z_][A-Za-z0-9_]*(?:\s*,\s*[A-Za-z_][A-Za-z0-9_]*)*)', src, re.M):
    for name in m.group(1).split(','):
        top_locals.add(name.strip())

lines = src.splitlines()
fn_starts = [i for i, l in enumerate(lines) if l.startswith('local function ')]
fn_starts.append(len(lines))
worst = (0, '')
for k in range(len(fn_starts) - 1):
    s, e = fn_starts[k], fn_starts[k + 1]
    body = '\n'.join(lines[s:e])
    fname = lines[s].split('(')[0]
    used = {w for w in re.findall(r'\b[A-Za-z_][A-Za-z0-9_]*\b', body) if w in top_locals}
    if len(used) > worst[0]:
        worst = (len(used), fname)
    if len(used) >= 45:
        print(f'HIGH UPVALUES ({len(used)}/60): {fname}')

print(f'Total top locals: {len(top_locals)}/200, Worst function upvalue upper-bound: {worst[0]}/60 ({worst[1]})')
if len(top_locals) >= 190 or worst[0] >= 58:
    raise SystemExit(1)
