#!/usr/bin/env python3
#
# test-install-driver.py - helpers for scripts/test-install
#
#   drive SOCKET LOG PHASE   drive lunar-install over the serial console:
#                            waits for text on the screen (terminal escape
#                            codes stripped) and sends keys. PHASE is
#                            install, login or capture
#   qga SOCKET ping          qemu host: is the guest agent answering?
#   qga SOCKET [--timeout N] -- CMD [ARG...]
#                            qemu host: run CMD through the guest agent and
#                            print JSON like "qm guest exec" does
#   hmp SOCKET COMMAND       qemu host: a monitor command (system_powerdown)
#   evidence SOCKET PREFIX   qemu host: what a failed VM shows and does, from
#                            its monitor: the VGA screen in PREFIX.png and
#                            the CPU registers in PREFIX.cpu.txt
#
# The settings of an install come from the environment: PASSWORD, LOADER,
# UEFI, TRANSFER_MIN, RAID, RAID_LEVEL, ROOTFS, RAID_PREP, BREAKBOOT,
# RAID_FIX.

import base64, json, os, re, select, socket, struct, sys, time, zlib

env = os.environ
START = time.time()         # for the timestamps in the output
# Cursor movements separate words; colours and charset switches can sit in
# the middle of a word (dialog colours the hotkey letter of a button).
MOVE = re.compile(rb'\x1b\[[0-9;?]*[ABCDEFGHJKdf]')
ESC = re.compile(rb'\x1b(\[[0-9;?]*[ -/]*[@-~]|[()][0-9A-Za-z]|[=>78DEHM]|\][^\x07]*\x07)')

class Term:
    def __init__(self, sock_path, log_path):
        deadline = time.time() + 60
        while True:
            try:
                self.s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                self.s.connect(sock_path)
                break
            except OSError:
                if time.time() > deadline:
                    sys.exit("driver: can't connect to " + sock_path)
                time.sleep(1)
        self.log = open(log_path, 'ab')
        self.raw = b''
        self.text = ''
        self.pos = 0

    def _read(self, wait):
        r, _, _ = select.select([self.s], [], [], wait)
        if not r:
            return
        data = self.s.recv(65536)
        if not data:
            sys.exit("driver: serial connection closed")
        self.log.write(data)
        self.log.flush()
        self.raw += data
        # keep a trailing, possibly incomplete escape sequence for later
        cut = self.raw.rfind(b'\x1b')
        if cut < 0 or len(self.raw) - cut > 32:
            cut = len(self.raw)
        chunk, self.raw = self.raw[:cut], self.raw[cut:]
        chunk = ESC.sub(b'', MOVE.sub(b' ', chunk)).replace(b'\x0e', b'').replace(b'\x0f', b'')
        chunk = re.sub(rb'[\x00-\x08\x0b-\x1f\x7f]', b' ', chunk)
        self.text += re.sub(r'\s+', ' ', chunk.decode('latin-1'))

    def expect(self, want, timeout, fail=()):
        """Wait for one of the strings in want; die on a string in fail."""
        want = [want] if isinstance(want, str) else list(want)
        start = time.time()
        deadline = start + timeout
        report = start + 60
        while True:
            seen = self.text[self.pos:]
            for f in fail:
                if f in seen:
                    sys.exit("driver: found '%s' on the console" % f)
            hits = [(seen.find(w), w) for w in want if w in seen]
            if hits:
                idx, w = min(hits)
                self.pos += idx + len(w)
                print("driver: %4ds saw '%s'" % (time.time() - START, w), flush=True)
                time.sleep(0.7)     # let dialog finish drawing
                self._read(0)
                return w
            now = time.time()
            if now >= report:
                # a sign of life with what is on the screen, so a hang
                # shows while it happens
                print("driver: %4ds still waiting %ds for %s; screen: ...%s"
                      % (now - START, now - start, want, self.text[-120:].strip()), flush=True)
                report = now + 60
            left = deadline - now
            if left <= 0:
                sys.exit("driver: timed out after %ds waiting for %s; screen: ...%s"
                         % (timeout, want, self.text[-200:].strip()))
            self._read(min(left, 1))

    def send(self, keys):
        self.s.sendall(keys.encode())
        time.sleep(0.3)

ENTER = '\r'
DOWN = '\x1bOB'        # vt102 (agetty's TERM on the serial console)
TAB = '\t'
t = None                # the console, set by drive()
password = env.get('PASSWORD', '')
fails = ('Problem creating', 'Problem mounting', 'Grub2 installation failed',
         'Cannot perform this step yet', 'ERROR: An error occurred')

rootfs = env.get('ROOTFS') or 'ext4'
uefi = bool(env.get('UEFI'))

def raid(ndisks):
    # a BIOS boot partition for grub2 (or an EFI system partition) and a
    # Linux RAID partition on each disk. prep() names the disks in disk
    # order: the kernel names don't always follow it
    disks = prep()
    if len(disks) != ndisks:
        sys.exit("driver: expected %d disks from the partitioning, got %s" % (ndisks, disks))
    members = [d + '2' for d in disks]
    t.send('W'); t.send(ENTER)          # W: software RAID
    t.expect('Create a new RAID array', 60)
    t.send(ENTER)                       # Create (the only entry)
    t.expect('Select a raid level', 60)
    # linear, 0, 1, 5, 6
    level = env['RAID_LEVEL']
    t.send(DOWN * {'1': 2, '5': 3}[level]); t.send(ENTER)
    t.expect('level %s raid array' % level, 60)
    t.send(ENTER)                       # md0, the first entry
    for dev in members:
        t.expect('Add a disk to the array', 60)
        t.send(ENTER)                   # Add disc
        t.expect('Device Selection Menu', 60)
        # The installer read the disks before they were partitioned:
        # "New" takes any device node
        t.send('N'); t.send(ENTER)
        t.expect('Enter special device node', 60)
        t.send(dev[len('/dev/'):] + ENTER)   # after the given "/dev/"
        # no warning about the 0xFD partition type any more (#102)
        t.expect('Add a disk to the array', 60, ('Linux RAID Autodetect',))
        t.pos -= len('Add a disk to the array')
    t.expect('Add a disk to the array', 60)
    t.send('s'); t.send(ENTER)          # start
    t.expect('Choose metadata version', 60)
    t.send(ENTER)                       # the default, 1.2
    # mdadm asks nothing on the terminal any more (#102)
    t.expect('Initialization of md0 succeeded', 120,
             ('[y/N]', 'Initialization and starting of the RAID array failed'))
    t.send(ENTER)                       # the success message
    t.expect('Create a new RAID array', 60)
    t.send(TAB); t.send(ENTER)          # Exit
    t.expect('Step 3 of 8', 60)
    start_partitions()
    assign('md0', rootfs, '/')
    if uefi:
        # the first disk's EFI system partition: -x keeps that disk
        assign(disks[0][len('/dev/'):] + '1', 'vfat', '/boot')
    done_partitions()

def single():
    # -f without -r: a BIOS boot partition (BIOS) or an EFI system partition
    # (UEFI), then / with the filesystem under test. With BIOS there is no
    # separate /boot: grub2 reads the kernels from that filesystem. With UEFI
    # /boot is left out at first, so the install step has to refuse
    prep()
    start_partitions()
    assign('sda2', rootfs, '/')
    done_partitions()

def prep():
    import subprocess
    # Partition the disks in the live system through the guest agent, as a
    # user would with cfdisk
    r = subprocess.run(['bash', '-c', env['RAID_PREP']], capture_output=True, text=True)
    print("driver: partitioned the disks: " + (r.stdout.strip() or r.stderr.strip()), flush=True)
    if r.returncode != 0:
        sys.exit("driver: partitioning through the guest agent failed")
    # "disks: /dev/sdX ..." (RAID): the members in disk order
    m = re.search(r'disks:((?: /dev/\w+)+)', r.stdout)
    return m.group(1).split() if m else []

def start_partitions():
    t.send('M'); t.send(ENTER)          # M: filesystems and mount points
    t.expect('Are you done making partitions', 60)
    t.send(ENTER)
    t.expect('Partition Selection Menu', 60)

FILESYSTEMS = ['ext4', 'btrfs', 'ext3', 'ext2', 'xfs', 'vfat']
MOUNTPOINTS = ['/', '/boot']

def assign(dev, fs, mnt):
    """In the Partition Selection Menu: format /dev/DEV as FS and mount it
    at MNT. The installer read the disks before they were partitioned, so
    the device goes in through "New", which takes any device node"""
    t.send('N'); t.send(ENTER)
    t.expect('Enter special device node', 60)
    t.send(dev + ENTER)                 # after the given "/dev/"
    t.expect('Filesystem Selection Menu', 60)
    t.send(DOWN * FILESYSTEMS.index(fs)); t.send(ENTER)
    t.expect('Select a mount point', 60)
    t.send(DOWN * MOUNTPOINTS.index(mnt)); t.send(ENTER)
    t.expect('Formatting it will destroy', 60)
    t.send(TAB); t.send(ENTER)          # yes (the default is no)
    if fs.startswith('ext'):
        t.expect('Check for errors', 60)
        t.send(ENTER)                   # no
    t.expect('Partition Selection Menu', 60)

def done_partitions():
    t.send(TAB); t.send(ENTER)          # Done
    t.expect('Step 5 of 8', 60, fails)
    t.send(ENTER)                       # S: swap file
    t.expect('Please enter the location', 60)
    t.send(ENTER)                       # /swapfile
    t.expect('Enter the size', 60)
    t.send(ENTER)

def drive(sock_path, log_path, phase):
    global t
    t = Term(sock_path, log_path)
    if phase == 'install':
        t.expect('Step 1 of 8', 300)
        t.send(ENTER)                       # I: introduction
        t.expect('WELCOME TO LUNAR', 60)    # the README
        t.send(ENTER)
        t.expect('Step 2 of 8', 60)
        t.send('F'); t.send(ENTER)          # one step forward
        t.expect('Step 3 of 8', 60)
        if env.get('RAID'):
            raid(int(env['RAID']))
        elif env['ROOTFS']:
            single()
        else:
            t.send(ENTER)                   # P: partition discs
            t.expect('Disk Selection Menu', 60)
            t.send(ENTER)                   # the first disk
            t.expect('Partitioning Menu', 60)
            t.send(ENTER)                   # express_mkpart
            t.expect('Are you certain', 60)
            t.send(ENTER)
        t.expect('Step 6 of 8', 120, fails)
        t.send(ENTER)                       # L: boot loader
        t.expect('Boot loader menu', 60)
        t.send('S' if env['LOADER'] == 'systemd' else 'G'); t.send(ENTER)
        if env['LOADER'] == 'grub2' and not uefi:
            # BIOS: which disk(s) grub2 goes on, asked here and not during
            # the install
            t.expect('grub2 MBR install', 60)
            t.send(ENTER)                   # the root disk
        # under UEFI grub2 goes on the EFI system partition: no disk to ask
        t.expect('Step 7 of 8', 60, ('grub2 MBR install',) if uefi else ())
        t.send(ENTER)                       # T: install lunar
        if env['ROOTFS'] and not env.get('RAID') and uefi:
            # no /boot yet: the install step must refuse before formatting
            # anything, and No (the default) goes back to the menu
            t.expect('no /boot partition is selected', 60, ('You should now be ready',))
            t.send(ENTER)
            t.expect('Install anyway?', 60)
            t.send(ENTER)
            t.expect('Step 7 of 8', 60, ('You should now be ready',))
            print("driver: the install step refused UEFI without a vfat /boot", flush=True)
            t.send('M'); t.send(ENTER)      # add the EFI system partition
            t.expect('Partition Selection Menu', 60)
            assign('sda1', 'vfat', '/boot')
            t.send(TAB); t.send(ENTER)      # Done
            t.expect('Step 7 of 8', 60, fails)
            t.send('T'); t.send(ENTER)
        t.expect('You should now be ready', 60, ('will not boot',))
        t.send(ENTER)
        t.expect('Are you ready to install lunar', 60)
        t.send(ENTER)
        if env.get('BREAKBOOT'):
            # grub2 can't go on disks without a BIOS boot partition: the
            # installer must say so instead of carrying on silently
            t.expect('no BIOS boot partition', int(env['TRANSFER_MIN']) * 60)
            t.send(ENTER)
            t.expect('could not be installed', 60)
            print("driver: the installer reported the boot loader failure", flush=True)
            t.send(ENTER)
        # the install asks nothing more: a dialog now (the grub2 disk) would
        # wait for an answer until the transfer timeout
        t.expect('Step 8 of 8', int(env['TRANSFER_MIN']) * 60, fails + ('grub2 MBR install',))
        if env.get('BREAKBOOT'):
            # leaving must warn, and No (the default) goes back to the menu
            t.send('Z'); t.send(ENTER)
            t.expect('No boot loader is installed', 60)
            t.send(ENTER)
            t.expect('Step 8 of 8', 60)
            print("driver: leaving warned about the missing boot loader", flush=True)
            # fix the disks as a user would in the shell, then retry from the
            # boot loader step
            import subprocess
            r = subprocess.run(['bash', '-c', env['RAID_FIX']], capture_output=True, text=True)
            print("driver: made partition 1 BIOS boot: " + (r.stdout.strip() or r.stderr.strip()), flush=True)
            if r.returncode != 0:
                sys.exit("driver: fixing the partition types through the guest agent failed")
            t.send('B'); t.send(ENTER)      # back to step 7
            t.expect('Step 7 of 8', 60)
            t.send('L'); t.send(ENTER)
            t.expect('Boot loader menu', 60)
            t.send('G'); t.send(ENTER)
            t.expect('grub2 MBR install', 60)
            t.send(ENTER)                   # the member disks
            t.expect('Step 7 of 8', 300, fails + ('could not be installed', 'no BIOS boot partition'))
            print("driver: the boot loader retry worked", flush=True)
            t.send('F'); t.send(ENTER)
            t.expect('Step 8 of 8', 60)
        # finish without a root password: the installer must ask for one
        # (root is locked otherwise) before it offers to reboot
        t.send('Z'); t.send(ENTER)
        t.expect('root account has no password', 60, ('Reboot now?', 'No boot loader is installed'))
        print("driver: leaving asked for the missing root password", flush=True)
        t.send(ENTER)
        t.expect('New Password', 60)
        t.send(password + ENTER)
        t.expect('Verify Password', 60)
        t.send(password + ENTER)
        t.expect('Reboot now?', 60, ('No boot loader is installed',))
        t.send('y')                         # the default is no
        print("driver: installation done, rebooting", flush=True)

    elif phase == 'capture':
        # record the console into the log until killed
        while True:
            t._read(5)

    elif phase == 'login':
        t.expect('login:', 600)
        t.send('root' + ENTER)
        t.expect('Password:', 60)
        t.send(password + ENTER)
        # The marker is split in the command line, so that the echo of the
        # typed command doesn't match.
        t.send("echo LOGIN''OK" + ENTER)
        t.expect(['LOGINOK', 'Login incorrect'], 60)
        if 'Login incorrect' in t.text[max(0, t.pos - 20):t.pos]:
            sys.exit("driver: root login failed")
        # password hashes and root's home must not be readable by others
        t.send("[ $(stat -c %a /etc/shadow) = 600 ] && [ $(stat -c %a /root) = 700 ]"
               " && echo PERMS''OK || { stat -c '%a %n' /etc/shadow /root; echo PERMS''BAD; }" + ENTER)
        if t.expect(['PERMSOK', 'PERMSBAD'], 60) == 'PERMSBAD':
            sys.exit("driver: /etc/shadow or /root has the wrong mode")
        print("driver: /etc/shadow is 0600 and /root 0700", flush=True)
        if env.get('RAID'):
            # the array as root sees it, into the serial log
            t.send("cat /proc/mdstat; mdadm --detail /dev/md0; echo MD''DONE" + ENTER)
            t.expect('MDDONE', 60)
            print("driver: logged /proc/mdstat and mdadm --detail /dev/md0", flush=True)
        t.send('exit' + ENTER)


# ---------------------------------------------------------------- guest agent
# For the qemu host: talks to qemu-guest-agent on its chardev socket and
# prints what "qm guest exec" prints, so the callers parse both the same way.

class Agent:
    def __init__(self, path, timeout):
        self.s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.s.settimeout(timeout)
        self.s.connect(path)
        self.buf = b''

    def call(self, cmd, args=None, timeout=10):
        msg = {'execute': cmd}
        if args is not None:
            msg['arguments'] = args
        self.s.sendall(json.dumps(msg).encode() + b'\n')
        return self.reply(timeout)

    def reply(self, timeout):
        self.s.settimeout(timeout)
        while b'\n' not in self.buf:
            data = self.s.recv(65536)
            if not data:
                raise OSError('agent connection closed')
            self.buf += data
        line, self.buf = self.buf.split(b'\n', 1)
        r = json.loads(line)
        if 'error' in r:
            raise OSError(r['error'].get('desc', 'agent error'))
        return r.get('return')

    def sync(self):
        # a reply to an earlier, abandoned command may still be queued: read
        # until the answer to this sync id comes back
        sid = int(time.time() * 1000) % 2**31
        self.s.sendall(json.dumps({'execute': 'guest-sync', 'arguments': {'id': sid}}).encode() + b'\n')
        # a guest without a running agent never answers: give up soon, the
        # callers poll again
        deadline = time.time() + 3
        while time.time() < deadline:
            try:
                if self.reply(max(deadline - time.time(), 0.1)) == sid:
                    return
            except ValueError:          # half a line of an old reply
                continue
            except OSError:             # timeout or connection closed
                break
        raise OSError('QEMU guest agent is not running')


def qga(argv):
    """qga SOCKET ping | qga SOCKET [--timeout N] -- CMD [ARG...]"""
    path, rest = argv[0], argv[1:]
    try:
        a = Agent(path, 10)
        a.sync()
        if rest == ['ping']:
            a.call('guest-ping')
            return 0
        timeout = 30
        if rest[:1] == ['--timeout']:
            timeout, rest = int(rest[1]), rest[2:]
        if rest[:1] == ['--']:
            rest = rest[1:]
        pid = a.call('guest-exec', {'path': rest[0], 'arg': rest[1:],
                                    'capture-output': True})['pid']
        deadline = time.time() + timeout
        while True:
            st = a.call('guest-exec-status', {'pid': pid})
            if st.get('exited') or time.time() > deadline:
                break
            time.sleep(0.5)
    except (OSError, ValueError) as e:
        print("%s" % e, file=sys.stderr)
        return 1
    out = {'exited': 1 if st.get('exited') else 0}
    if 'exitcode' in st:
        out['exitcode'] = st['exitcode']
    for k in ('out-data', 'err-data'):
        if k in st:
            out[k] = base64.b64decode(st[k]).decode('utf-8', 'replace')
    print(json.dumps(out))
    return 0


def hmp(argv):
    """hmp SOCKET COMMAND...: a human monitor command, e.g. system_powerdown"""
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(10)
    s.connect(argv[0])
    time.sleep(0.3)
    s.recv(65536)                       # the banner and prompt
    s.sendall((' '.join(argv[1:]) + '\n').encode())
    time.sleep(0.5)
    try:
        print(s.recv(65536).decode('utf-8', 'replace').split('\n', 1)[-1].rsplit('(qemu)', 1)[0].strip())
    except socket.timeout:
        pass
    return 0


class Monitor:
    """The human monitor, for commands whose whole answer matters."""
    PROMPT = b'(qemu) '

    def __init__(self, path):
        self.s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.s.settimeout(10)
        self.s.connect(path)
        self._answer()                  # the banner

    def _answer(self):
        buf = b''
        while not buf.endswith(self.PROMPT):
            data = self.s.recv(65536)
            if not data:
                raise OSError('monitor connection closed')
            buf += data
        return buf[:-len(self.PROMPT)]

    def run(self, command):
        self.s.sendall(command.encode() + b'\n')
        # the first line is the echo of the command
        return self._answer().decode('utf-8', 'replace').partition('\n')[2].replace('\r', '').strip()


def ppm_to_png(ppm):
    """The PNG of a binary PPM (P6, 8 bits), what screendump writes: a qemu
    built without libpng has no other format."""
    m = re.match(rb'P6\s+(\d+)\s+(\d+)\s+255\s', ppm)
    if not m:
        raise ValueError('not a PPM image')
    width, height = int(m.group(1)), int(m.group(2))
    pixels, row = ppm[m.end():], width * 3
    if len(pixels) < row * height:
        raise ValueError('the PPM image is cut off')
    raw = b''.join(b'\0' + pixels[y * row:(y + 1) * row] for y in range(height))

    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', width, height, 8, 2, 0, 0, 0))
            + chunk(b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b''))


def evidence(sock_path, prefix):
    """evidence SOCKET PREFIX: PREFIX.png and PREFIX.cpu.txt. One that can't
    be had doesn't stop the other."""
    prefix = os.path.abspath(prefix)    # qemu runs in another directory
    ppm = prefix + '.ppm'
    rc = 0
    try:
        mon = Monitor(sock_path)
    except OSError as e:
        print("driver: no answer from the VM's monitor: %s" % e, flush=True)
        return 1
    try:
        said = mon.run('screendump ' + ppm)
        if not os.path.exists(ppm):
            raise OSError(said or 'screendump wrote nothing')
        with open(ppm, 'rb') as f:
            png = ppm_to_png(f.read())
        with open(prefix + '.png', 'wb') as f:
            f.write(png)
        print("driver: the VM's screen is in %s.png" % prefix, flush=True)
    except (OSError, ValueError) as e:
        print("driver: no screenshot: %s" % e, flush=True)
        rc = 1
    finally:
        if os.path.exists(ppm):
            os.unlink(ppm)
    try:
        # several samples: the same RIP in all of them is a halted or stuck
        # CPU, a changing one runs
        with open(prefix + '.cpu.txt', 'w') as f:
            f.write('== info status\n%s\n' % mon.run('info status'))
            for n in range(1, 4):
                f.write('\n== info registers -a, sample %d of 3, one second apart\n%s\n'
                        % (n, mon.run('info registers -a')))
                f.flush()
                if n < 3:
                    time.sleep(1)
        print("driver: the VM's CPU registers are in %s.cpu.txt" % prefix, flush=True)
    except OSError as e:
        print("driver: no CPU registers: %s" % e, flush=True)
        rc = 1
    return rc


if __name__ == '__main__':
    cmd, args = (sys.argv[1], sys.argv[2:]) if len(sys.argv) > 1 else ('', [])
    if cmd == 'drive' and len(args) == 3:
        drive(*args)
    elif cmd == 'qga' and len(args) >= 2:
        sys.exit(qga(args))
    elif cmd == 'hmp' and len(args) >= 2:
        sys.exit(hmp(args))
    elif cmd == 'evidence' and len(args) == 2:
        sys.exit(evidence(*args))
    else:
        sys.exit("usage: test-install-driver.py drive SOCKET LOG PHASE | "
                 "qga SOCKET ping | qga SOCKET [--timeout N] -- CMD... | hmp SOCKET COMMAND | "
                 "evidence SOCKET PREFIX")
