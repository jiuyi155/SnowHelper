import sys, re
sys.path.insert(0, r'C:\Users\lenovo\work\a15_krw')
from kc import Kernelcache
from capstone import *
off = sys.argv[1]
kc = Kernelcache(r'C:\Users\lenovo\work\sptm27\24A435_kernel.bin')
img = kc.image('com.apple.driver.AppleH11ANEInterface')
seg = [s for s in img.segs if s.name=='__TEXT_EXEC'][0]
data = kc.read(img, seg.vmaddr, seg.filesize)
md = Cs(CS_ARCH_ARM64, CS_MODE_ARM); md.skipdata=True; md.detail=True
insns = list(md.disasm(data, seg.vmaddr))
for i,ins in enumerate(insns):
    op=ins.op_str
    if re.search(r'#'+off+r'\]', op) and ('ldr' in ins.mnemonic or 'ldrb' in ins.mnemonic or 'ldrh' in ins.mnemonic):
        print('%x %s %s' % (ins.address, ins.mnemonic, op))
