import struct,sys
d=open(sys.argv[1],'rb').read(); page=int(sys.argv[2],16); off=int(sys.argv[3],16)
ta,ts,tf=0x100008000,0x3fd5170,0x8000
n=ts//4; ins=struct.unpack_from('<%dI'%n,d,tf)
for i,w in enumerate(ins):
    if (w&0x9F000000)==0x90000000:  # ADRP
        rd=w&31; immlo=(w>>29)&3; immhi=(w>>5)&0x7FFFF
        imm=((immhi<<2)|immlo)<<12
        if imm&(1<<32): imm-=1<<33
        pc=ta+i*4
        if (pc&~0xFFF)+imm!=page: continue
        for j in range(i+1,min(i+12,n)):
            v=ins[j]
            # STRB/LDRB unsigned imm: 0x39000000 (strb) 0x39400000 (ldrb)
            if (v&0xFFC00000) in (0x39000000,0x39400000) and ((v>>5)&31)==rd and ((v>>10)&0xFFF)==off:
                print(hex(ta+j*4), 'strb' if (v&0xFFC00000)==0x39000000 else 'ldrb')
