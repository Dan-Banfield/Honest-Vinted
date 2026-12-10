import sys, struct
data=open(sys.argv[1],'rb').read()
words=sys.argv[2:]
n=len(data)//4
ins=struct.unpack_from('<%dI'%n, data, 0)
# index movz positions by (imm16,hw=0)
from collections import defaultdict
movz=defaultdict(list)
for i,w in enumerate(ins):
    if (w & 0xFFE00000)==0xD2800000:
        movz[(w>>5)&0xFFFF].append(i)
def chunks(s):
    b=s.encode()[:8].ljust(8,b'\0')
    return [struct.unpack_from('<H',b,k*2)[0] for k in range(4)]
for word in words:
    c=chunks(word); hits=0
    for i in movz.get(c[0],[]):
        rd=ins[i]&31; need={1:c[1],2:c[2],3:c[3]}
        for j in range(i+1,min(i+8,n)):
            w=ins[j]
            if (w&0xFF800000)==0xF2800000 and (w&31)==rd:
                hw=(w>>21)&3
                if need.get(hw)==((w>>5)&0xFFFF): need.pop(hw)
        need={k:v for k,v in need.items() if v!=0}
        if not need:
            hits+=1
            if len(sys.argv)>0 and "-v" in __import__("os").environ.get("SS_VERBOSE",""): print("  at", hex(0x100000000+i*4))
    print(word, hits)
