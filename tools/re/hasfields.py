import sys, subprocess, re
# print types having all listed fields
want = sys.argv[2].split(',')
out = subprocess.run([sys.executable,'-I',sys.argv[3],sys.argv[1],'.'],capture_output=True,text=True).stdout
cur=None; fields=[]; blocks=[]
for line in out.splitlines():
    if line.startswith('== '):
        if cur: blocks.append((cur,fields))
        cur=line; fields=[]
    else:
        fields.append(line.strip())
if cur: blocks.append((cur,fields))
for name,f in blocks:
    names=[x.split(' : ')[0] for x in f]
    if all(w in names for w in want):
        print(name); print('   ', ', '.join(x for x in f))
