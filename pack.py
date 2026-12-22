from pathlib import Path
import struct,sys
def block(key,data):
    return key.encode()+struct.pack(">I",len(data)+8)+data
data=b''
for n,keys in zip([16,32,128,256,512],['icp4ic11','icp5ic12','ic07ic13','ic08ic14','ic09ic10']):
    for suffix,key in zip(['','@2x'],[keys[:4],keys[4:]]):
        data+=block(key,(Path(sys.argv[1])/f'icon_{n}x{n}{suffix}.png').read_bytes())
Path(sys.argv[2]).write_bytes(block('icns',data))
