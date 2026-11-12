import subprocess, sys, time, os, select
S, pre, hostcmd, post = sys.argv[1:5]
k=S+'/build/ib-bin/openwrt-25.12.6-mi10-armsr-armv8-generic-kernel.bin'
rd=S+'/qemu/initramfs.cpio'
p=subprocess.Popen(['qemu-system-aarch64','-M','virt','-cpu','cortex-a57','-m','512','-smp','2','-nographic','-no-reboot',
    '-kernel',k,'-initrd',rd,'-append','panic=-1 console=ttyAMA0 androidboot.serialno=TESTSERIAL123',
    '-nic','user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:8080-:80'],
    stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.STDOUT)
buf=b''; log=open(S+'/qemu/console.log','wb')
def read_until(pat, timeout):
    global buf
    end=time.time()+timeout
    while time.time()<end:
        r,_,_=select.select([p.stdout],[],[],0.5)
        if r:
            c=os.read(p.stdout.fileno(),65536)
            if not c: return False
            buf+=c; log.write(c); log.flush()
            if pat in buf: buf=b''; return True
    return False
def run(cmdfile):
    for c in open(cmdfile).read().splitlines():
        if not c.strip(): continue
        p.stdin.write((c+"; echo __END__\n").encode()); p.stdin.flush()
        read_until(b"__END__\r\n",400)
print('booted:', read_until(b'Please press Enter to activate this console',240))
p.stdin.write(b"\n"); p.stdin.flush(); read_until(b'# ',20)
run(pre)
r=subprocess.run(hostcmd, shell=True, capture_output=True, text=True)
print("HOST:", r.stdout.strip(), r.stderr.strip()[-2000:])
run(post)
p.stdin.write(b"poweroff\n"); p.stdin.flush(); read_until(b'Power down',60); p.kill()
