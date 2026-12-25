import sys, time
from luaparser import ast
path = sys.argv[1]
src = open(path, encoding='utf-8').read()
print('read bytes:', len(src), flush=True)
t = time.time()
try:
    ast.parse(src)
    print('SYNTAX OK in %.1fs' % (time.time() - t), flush=True)
except Exception as e:
    print('SYNTAX ERROR:', type(e).__name__, e, flush=True)
    sys.exit(1)
