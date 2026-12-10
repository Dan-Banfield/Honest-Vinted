import struct, sys
data=open(sys.argv[1],'rb').read(); target=int(sys.argv[2],16)-0x100000000
for off in range(0,len(data)-8,8):
    raw=struct.unpack_from('<Q',data,off)[0]
    if raw>>63==0 and (raw&0xFFFFFFFFF)==target: print('ptr at fileoff',hex(off))
