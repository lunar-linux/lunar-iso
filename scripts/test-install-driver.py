#!/usr/bin/env python3
#
# test-install-driver.py - helpers for scripts/test-install
#
#   drive SOCKET LOG PHASE   drive lunar-install over the serial console:
#                            waits for text on the screen (terminal escape
#                            codes stripped) and sends keys. PHASE is
#                            install, login, unlock or capture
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
# RAID_FIX, LAYOUT, SCENARIO. PASSPHRASE is set when the installed system asks
# for it at boot; login answers on the serial console, and so does unlock with
# LOADER=grub2. With systemd-boot unlock types it on the VGA console: MONITOR
# is shell code that runs $1 in the VM's monitor. INSTALLED is a command that
# succeeds when the guest agent of the installed system answers.

import base64, codecs, json, os, re, select, shutil, socket, struct, subprocess, sys, tempfile, time, zlib

env = os.environ
START = time.time()         # for the timestamps in the output
# Cursor movements separate words; colours and charset switches can sit in
# the middle of a word (dialog colours the hotkey letter of a button).
MOVE = re.compile(rb'\x1b\[[0-9;?]*[ABCDEFGHJKdf]')
ESC = re.compile(rb'\x1b(\[[0-?]*[ -/]*[@-~]|[()][0-9A-Za-z]|[=>78DEHM]|\][^\x07\x1b]*(?:\x07|\x1b\\))')

# an escape sequence the rest of which is still to come
PARTIAL = re.compile(rb'\x1b(\[[0-?]*[ -/]*|[()]|\][0-9][^\x07\x1b]*\x1b?|\])?\Z')

def die(why):
    """The end of the test. scripts/run-tests looks for this marker"""
    sys.exit("driver: FAIL: " + why)

class Screen:
    """What the terminal shows. The stream of text is not enough for lists:
    which entry is selected is an attribute, and dialog redraws only what
    changes."""
    TOKEN = re.compile(rb'\x1b\[([0-?]*)[ -/]*([@-~])|\x1b[()][0-9A-Za-z]|\x1b([=>78DEHMc])'
                       rb'|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|([\x00-\x1a\x1c-\x1f\x7f])|([^\x00-\x1f\x7f]+)')
    BLANK = (' ', False, False)         # character, highlighted, line drawing

    def __init__(self, rows=24, cols=80):
        self.rows, self.cols = rows, cols
        self.cells = [[self.BLANK] * cols for _ in range(rows)]
        self.y = self.x = 0
        self.saved = (0, 0)
        self.top, self.bottom = 0, rows - 1
        self.hi = self.acs = self.insert = False
        self.clears = 0                 # every dialog clears the screen first
        self.codes = set()              # of the CSI sequences seen
        self.pending = b''
        self.utf8 = codecs.getincrementaldecoder('utf-8')('replace')

    def feed(self, data):
        data = self.pending + data
        i = 0
        while i < len(data):
            m = self.TOKEN.match(data, i)
            if not m:
                if PARTIAL.match(data, i) and len(data) - i < 400:
                    break
                i += 1
                continue
            i = m.end()
            if m.group(5):
                for c in self.utf8.decode(m.group(5)):
                    self.put(c)
            elif m.group(4):
                self.control(m.group(4))
            elif m.group(3):
                self.escape(m.group(3))
            elif m.group(2):
                self.csi(m.group(1).decode(), m.group(2).decode())
            elif m.group(0)[:2] == b'\x1b(':
                self.acs = m.group(0)[2:] == b'0'
        self.pending = data[i:]

    def put(self, c):
        if self.x >= self.cols:
            self.x = 0
            self.down()
        row = self.cells[self.y]
        if self.insert:
            row.insert(self.x, self.BLANK)
            row.pop()
        line = (self.acs and '`' <= c <= '~') or '\u2500' <= c <= '\u257f'
        if line:
            c = '|' if c in 'x\u2502' else '-'
        row[self.x] = (c, self.hi, line)
        self.x += 1

    def down(self):
        if self.y == self.bottom:
            self.scroll(self.top, 1)
        elif self.y < self.rows - 1:
            self.y += 1

    def scroll(self, top, n):
        """n lines up from row top to the end of the region; down when n < 0"""
        if not top <= self.bottom:
            return
        size = self.bottom + 1 - top
        n = max(-size, min(n, size))
        new = [[self.BLANK] * self.cols for _ in range(abs(n))]
        area = self.cells[top:self.bottom + 1]
        self.cells[top:self.bottom + 1] = area[n:] + new if n > 0 else new + area[:size + n]

    def control(self, c):
        if c == b'\r':
            self.x = 0
        elif c in b'\n\x0b\x0c':
            self.down()
        elif c == b'\b':
            self.x = max(min(self.x, self.cols - 1) - 1, 0)
        elif c == b'\t':
            self.x = min(self.x // 8 * 8 + 8, self.cols - 1)
        elif c in b'\x0e\x0f':
            self.acs = c == b'\x0e'

    def escape(self, c):
        if c == b'7':
            self.saved = (self.y, self.x)
        elif c == b'8':
            self.y, self.x = self.saved
        elif c in b'DE':
            self.down()
            if c == b'E':
                self.x = 0
        elif c == b'M':
            if self.y == self.top:
                self.scroll(self.top, -1)
            else:
                self.y = max(self.y - 1, 0)
        elif c == b'c':
            clears, codes = self.clears, self.codes
            self.__init__(self.rows, self.cols)
            self.clears, self.codes = clears + 1, codes

    def csi(self, args, c):
        self.codes.add(c)
        if not re.fullmatch('[0-9;]*', args):
            return                      # private, or not for the screen
        nums = [int(a) if a else 0 for a in args.split(';')]
        n = max(nums[0], 1)
        row, x = self.cells[self.y], min(self.x, self.cols - 1)
        if c in 'Hf':
            self.y = min(n, self.rows) - 1
            self.x = min(max((nums + [1])[1], 1), self.cols) - 1
        elif c == 'A':
            self.y = max(self.y - n, 0)
        elif c in 'Be':
            self.y = min(self.y + n, self.rows - 1)
        elif c in 'Ca':
            self.x = min(x + n, self.cols - 1)
        elif c == 'D':
            self.x = max(x - n, 0)
        elif c in 'G`':
            self.x = min(n, self.cols) - 1
        elif c == 'd':
            self.y = min(n, self.rows) - 1
        elif c == 'J':
            if nums[0] == 0:
                row[x:] = [self.BLANK] * (self.cols - x)
            elif nums[0] == 1:
                row[:x + 1] = [self.BLANK] * (x + 1)
            for y in range(self.rows):
                if nums[0] >= 2 or (nums[0] == 0 and y > self.y) or (nums[0] == 1 and y < self.y):
                    self.cells[y] = [self.BLANK] * self.cols
            if nums[0] >= 2 or (nums[0] == 0 and self.y == x == 0):
                self.clears += 1
        elif c == 'K':
            start, end = {0: (x, self.cols), 1: (0, x + 1)}.get(nums[0], (0, self.cols))
            row[start:end] = [self.BLANK] * (end - start)
        elif c == 'X':
            end = min(x + n, self.cols)
            row[x:end] = [self.BLANK] * (end - x)
        elif c == '@':
            row[x:] = ([self.BLANK] * n + row[x:])[:self.cols - x]
        elif c == 'P':
            row[x:] = (row[x + n:] + [self.BLANK] * n)[-(self.cols - x):]
        elif c == 'L':
            self.scroll(self.y, -n)
        elif c == 'M':
            self.scroll(self.y, n)
        elif c in 'ST':
            self.scroll(self.top, n if c == 'S' else -n)
        elif c == 'b' and self.x > 0:
            cell = row[self.x - 1]
            for _ in range(min(n, self.cols - self.x)):
                row[self.x] = cell
                self.x += 1
        elif c == 'r':
            self.top = n - 1
            self.bottom = min((nums + [0])[1] or self.rows, self.rows) - 1
            self.y = self.x = 0
        elif c in 'hl' and nums[0] == 4:
            self.insert = c == 'h'
        elif c == 'm':
            for a in nums:
                if a in (7, 44):        # reverse; a blue background with colours
                    self.hi = True
                elif a in (0, 27, 49) or 40 <= a <= 47:
                    self.hi = False

    def dialog(self):
        """The text in the dialog box, without its lines. Other programs'
        output has no lines around it and is left out."""
        text = []
        for row in self.cells:
            if any(cell[2] for cell in row):
                text.append(''.join(' ' if cell[2] else cell[0] for cell in row))
        return ' '.join(' '.join(text).split())

    def entries(self):
        """The visible entries of the list in the box: (text, selected). The
        text of the selected one is highlighted unlike the box: without
        colours the box is in reverse video, and that entry is not"""
        found = []
        for row in self.cells:
            lines = [x for x, cell in enumerate(row) if cell[2] and cell[0] == '|']
            # the borders of the box and those of the list in it
            if len(lines) >= 4:
                item = row[lines[1] + 1:lines[-2]]
                text = ''.join(cell[0] for cell in item).strip()
                if text and not any(cell[2] for cell in item):
                    last = [cell for cell in item if cell[0] != ' '][-1]
                    found.append((text, last[1] != row[lines[1]][1]))
        return found

    def button(self):
        """The label of the selected button: dialog leaves the cursor on it,
        the only sign on a terminal without colours"""
        text = ''.join(cell[0] for cell in self.cells[self.y])
        for m in re.finditer(r'<\s*([^<>]+?)\s*>', text):
            if m.start() <= self.x < m.end():
                return m.group(1)
        return ''


# Boxes that must not appear, whatever is waited for. A case that expects one
# takes it out of Term.unwanted
UNWANTED = [
    'The boot configuration of the new system is incomplete',
    'failed:',                          # luks_failed, lvm_try
    'Installation will continue',       # swap could not be made or used
    'Swap is not encrypted',
    'would not be encrypted',           # a volume group with a plain disk
    "the boot loader can't read",       # /boot or / encrypted
    'where the boot loader may not find',
    "can't start a system with",
    'erases everything on it',          # content where none is expected
    'will be closed first',
    "can't be erased",
    'This disk is too small',
    'There is nothing to encrypt',
    'There are no unused partitions',
    'is not a valid device node',
    'is already in use!',
    'Passphrases did not match',
    'Wrong passphrase',
    'Use at least 8 characters',
    'At boot you will type it with',
]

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
                    die("can't connect to " + sock_path)
                time.sleep(1)
        self.log = open(log_path, 'ab')
        self.raw = b''
        self.text = ''
        self.pos = 0
        self.screen = Screen()
        self.drawn = 0                  # Screen.clears at the last dialog seen
        self.unwanted = []              # set during the installation

    def _read(self, wait):
        r, _, _ = select.select([self.s], [], [], wait)
        if not r:
            return False
        data = self.s.recv(65536)
        if not data:
            die("serial connection closed")
        self.log.write(data)
        self.log.flush()
        self.screen.feed(data)
        self.raw += data
        # keep an incomplete escape sequence at the end for later
        m = PARTIAL.search(self.raw)
        cut = m.start() if m and len(self.raw) - m.start() < 400 else len(self.raw)
        chunk, self.raw = self.raw[:cut], self.raw[cut:]
        chunk = ESC.sub(b'', MOVE.sub(b' ', chunk)).replace(b'\x0e', b'').replace(b'\x0f', b'')
        chunk = re.sub(rb'[\x00-\x08\x0b-\x1f\x7f]', b' ', chunk)
        self.text += re.sub(r'\s+', ' ', chunk.decode('latin-1'))
        return True

    def settle(self):
        """Read until the box on the screen is complete: at least 0.7 seconds,
        then until nothing comes for 0.2. Sleeping instead loses most of the
        box: qemu sends single bytes, and the socket is full after 278"""
        start = time.time()
        while time.time() - start < 0.7:
            self._read(0.1)
        while time.time() - start < 5 and self._read(0.2):
            pass

    def check_unwanted(self):
        shown = self.screen.dialog()
        for u in self.unwanted:
            if u in shown:
                self.settle()           # the rest of the box
                die("the installer shows '%s': %s" % (u, self.screen.dialog()[:900]))

    def see(self, want, timeout=60, fail=()):
        """Wait for a new dialog with one of the strings in want, also when
        they are broken over lines; die on a string in fail"""
        want = [want] if isinstance(want, str) else list(want)
        deadline = time.time() + timeout
        while True:
            self.check_unwanted()
            shown = self.screen.dialog() if self.screen.clears > self.drawn else ''
            for f in fail:
                if f in shown:
                    die("found '%s' on the screen: %s" % (f, shown[:900]))
            hits = [w for w in want if w in shown]
            if hits:
                print("driver: %4ds saw '%s'" % (time.time() - START, hits[0]), flush=True)
                self.drawn = self.screen.clears
                self.settle()
                self.pos = len(self.text)
                return hits[0]
            left = deadline - time.time()
            if left <= 0:
                die("timed out after %ds waiting for %s; the screen shows: %s"
                    % (timeout, want, self.screen.dialog()[:900] or self.text[-200:].strip()))
            self._read(min(left, 1))

    def key(self, keys, state):
        """Send keys; wait until state() changes, at most 2 seconds"""
        before = state()
        self.s.sendall(keys.encode())
        deadline = time.time() + 2
        while state() == before and time.time() < deadline:
            self._read(0.1)
        # the rest of the change: the old entry is drawn before the new one
        while self._read(0.2):
            pass
        return state() != before

    def choose(self, tag, press='\r'):
        """Select the entry of the list that starts with tag, wherever it is,
        and press a key on it"""
        def entry(text):
            text = re.sub(r'^\[.\] ', '', text)      # of a checklist
            return text == tag or text.startswith(tag + ' ')
        state = self.screen.entries
        move, turned, seen = DOWN, False, []
        for _ in range(200):
            rows = state()
            seen += [text for text, _ in rows if text not in seen]
            now = [n for n, (_, selected) in enumerate(rows) if selected]
            there = [n for n, (text, _) in enumerate(rows) if entry(text)]
            if not now:
                break
            if now[0] in there:
                self.send(press)
                return
            if there:
                move = DOWN if there[0] > now[0] else UP
            if not self.key(move, state):       # the end of the list
                if turned:
                    break
                move, turned = (UP if move == DOWN else DOWN), True
        die("can't select '%s' in the list: %s" % (tag, seen or self.screen.dialog()[:900]))

    def press(self, label):
        """Press the button with this label"""
        for _ in range(5):
            if self.screen.button() == label:
                self.send(ENTER)
                return
            self.key(TAB, self.screen.button)
        die("no button '%s': %s" % (label, self.screen.dialog()[:900]))

    def expect(self, want, timeout, fail=()):
        """Wait for one of the strings in want; die on a string in fail."""
        want = [want] if isinstance(want, str) else list(want)
        start = time.time()
        deadline = start + timeout
        report = start + 60
        while True:
            seen = self.text[self.pos:]
            self.check_unwanted()
            for f in fail:
                if f in seen:
                    die("found '%s' on the console" % f)
            hits = [(seen.find(w), w) for w in want if w in seen]
            if hits:
                idx, w = min(hits)
                self.pos += idx + len(w)
                print("driver: %4ds saw '%s'" % (time.time() - START, w), flush=True)
                self.drawn = self.screen.clears
                self.settle()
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
                die("timed out after %ds waiting for %s; screen: ...%s"
                    % (timeout, want, self.text[-200:].strip()))
            self._read(min(left, 1))

    def send(self, keys):
        self.s.sendall(keys.encode())
        time.sleep(0.3)

ENTER = '\r'
DOWN = '\x1bOB'        # vt102 (agetty's TERM on the serial console)
UP = '\x1bOA'
TAB = '\t'
t = None                # the console, set by drive()
password = env.get('PASSWORD', '')
fails = ('Problem creating', 'Problem mounting', 'Grub2 installation failed',
         'Cannot perform this step yet', 'ERROR: An error occurred')

rootfs = env.get('ROOTFS') or 'ext4'
uefi = bool(env.get('UEFI'))
layout = env.get('LAYOUT') or 'standard'
scenario = env.get('SCENARIO', '')
passphrase = env.get('PASSPHRASE', '')
parts = {}              # what prep() made: root, home and boot of a scenario

def part(disk, n):
    return disk + ('p' if disk[-1].isdigit() else '') + str(n)

def raid(ndisks):
    # a BIOS boot partition for grub2 (or an EFI system partition) and a
    # Linux RAID partition on each disk. prep() names the disks in disk
    # order: the kernel names don't always follow it
    disks = prep()
    if len(disks) != ndisks:
        die("expected %d disks from the partitioning, got %s" % (ndisks, disks))
    members = [part(d, 2) for d in disks]
    t.send('W'); t.send(ENTER)          # W: software RAID
    t.expect('Create a new RAID array', 60)
    t.send(ENTER)                       # Create (the only entry)
    t.expect('Select a raid level', 60)
    level = env['RAID_LEVEL']
    t.choose(level)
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
    t.expect('Initialization of', 120,
             ('[y/N]', 'Initialization and starting of the RAID array failed'))
    md = re.search(r'Initialization of (md\d+) succeeded', t.screen.dialog())
    if not md:
        die("the array was not started: " + t.screen.dialog()[:900])
    t.send(ENTER)                       # the success message
    t.expect('Create a new RAID array', 60)
    t.send(TAB); t.send(ENTER)          # Exit
    t.expect('Step 3 of 8', 60)
    if scenario == 'raid':
        raid_lvm('/dev/' + md.group(1))
        return
    start_partitions()
    assign(md.group(1), rootfs, '/')
    if uefi:
        # the first disk's EFI system partition: -x keeps that disk
        assign(part(disks[0], 1)[len('/dev/'):], 'vfat', '/boot')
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

def guided():
    """The guided layout of step P on the first disk"""
    t.send(ENTER)                       # P: partition discs
    t.expect('Disk Selection Menu', 60)
    t.send(ENTER)                       # the first disk
    t.expect('Partitioning Menu', 60)
    t.choose('express_mkpart')
    t.see('Disk layout for')
    t.choose(layout)
    if layout.startswith('encrypted'):
        new_passphrase()
    if layout.endswith('lvm'):
        t.see('Size of the root volume')
        t.send(ENTER)                   # the size it proposes
    t.see('will be erased', fail=('Size of the root volume', 'Passphrase'))
    if ('encrypted' in t.screen.dialog()) != layout.startswith('encrypted'):
        die("wrong summary for the layout %s: %s" % (layout, t.screen.dialog()[:900]))
    t.send(ENTER)                       # yes, the default

def new_passphrase():
    t.see('Passphrase for the encryption')
    t.send(passphrase + ENTER)
    t.see('Enter the passphrase again')
    t.send(passphrase + ENTER)

def encrypt_step():
    t.send('Y'); t.send(ENTER)
    t.see('Please select a partition, RAID array or volume')

def opened(dev, text, name):
    """The message after encrypting or unlocking dev, back to the menu"""
    t.see(text, 120, ('Passphrase for',))
    if '%s /dev/mapper/%s.' % (text, name) not in t.screen.dialog():
        die("%s should be open as %s: %s" % (dev, name, t.screen.dialog()[:900]))
    t.send(ENTER)
    t.see('Please select a partition, RAID array or volume')

def encrypt(dev, name):
    encrypt_step()
    t.choose(dev)
    t.see('Encrypting erases everything on %s.' % dev)
    t.press('Yes')                      # the default is no
    new_passphrase()
    opened(dev, 'is encrypted and open as', name)
    t.press('Done')
    t.see('of 8')

def home():
    # / plain, /home on LUKS. The installer read the disk before it was
    # partitioned; fdisk makes it read the disk again
    prep()
    disk = re.sub(r'(?<=\d)p\d+$|(?<=[a-z])\d+$', '', parts['root'])
    t.send('P'); t.send(ENTER)
    t.see('Disk Selection Menu')
    t.choose(disk)
    t.see('Partitioning Menu')
    t.choose('fdisk')
    t.see('Are you certain')
    t.send(ENTER)
    t.expect('Command (m for help)', 60)
    t.send('q' + ENTER)
    t.see('Step 4 of 8')
    encrypt(parts['home'], 'crypt0')
    start_partitions()
    pick(parts['root'], 'ext4', '/')
    pick('/dev/mapper/crypt0', 'ext4', '/home')
    pick_boot()
    done_partitions()

def raid_lvm(md):
    # LUKS on the array, the group lunar on that, / on its volume root
    encrypt(md, 'crypt0')
    t.send('G'); t.send(ENTER)
    t.see('LVM volume groups')
    t.choose('New group')
    t.see('Name of the new volume group')
    if not any(text == 'lunar' for text in input_fields()):
        die("the name lunar is not proposed: " + t.screen.dialog()[:900])
    t.send(ENTER)
    t.see('Disks for volume group lunar')
    t.choose('/dev/mapper/crypt0', ' ')
    while t._read(0.5):
        pass
    ticked = [text for text, _ in t.screen.entries() if re.match(r'\[\S\] ', text)]
    if len(ticked) != 1 or '/dev/mapper/crypt0' not in ticked[0]:
        die("crypt0 alone should be ticked: %s" % t.screen.entries())
    t.send(ENTER)
    t.see('LVM volume groups')
    t.choose('lunar')
    t.see('Volume group "lunar"')
    t.choose('New volume')
    t.see('Name of the new volume')
    t.send('root' + ENTER)
    t.see('Size in GB (1-')
    t.send(ENTER)                       # all of it
    t.see('Volume group "lunar"')
    t.press('Back')
    t.see('LVM volume groups')
    t.press('Done')
    t.see('of 8')
    start_partitions()
    pick('/dev/lunar/root', 'ext4', '/')
    pick_boot()
    done_partitions()

def input_fields():
    return [text for text, _ in t.screen.entries()]

def keep():
    # / is unlocked first, so it is crypt0, and formatted. /home has the same
    # passphrase, must open without asking for it, and is kept
    prep()
    encrypt_step()
    t.choose(parts['root'])
    t.see('This device is encrypted and locked')
    t.choose('Unlock')
    t.see('Passphrase for %s:' % parts['root'])
    t.send(passphrase + ENTER)
    opened(parts['root'], 'is open as', 'crypt0')
    t.choose(parts['home'])
    t.see('This device is encrypted and locked')
    t.choose('Unlock')
    opened(parts['home'], 'is open as', 'crypt1')
    t.press('Done')
    t.see('of 8')
    start_partitions()
    pick('/dev/mapper/crypt0', 'ext4', '/')
    pick('/dev/mapper/crypt1', 'ext4', '/home', False)
    pick_boot()
    done_partitions()

def prep():
    # Partition the disks in the live system through the guest agent, as a
    # user would with cfdisk
    r = subprocess.run(['bash', '-c', env['RAID_PREP']], capture_output=True, text=True)
    print("driver: partitioned the disks: " + (r.stdout.strip() or r.stderr.strip()), flush=True)
    if r.returncode != 0:
        die("partitioning through the guest agent failed")
    # "parts: root=/dev/sda2 ..." (-M)
    m = re.search(r'parts:((?: \w+=/dev/\w+)+)', r.stdout)
    parts.update(p.split('=') for p in (m.group(1).split() if m else []))
    # "disks: /dev/sdX ..." (RAID): the members in disk order
    m = re.search(r'disks:((?: /dev/\w+)+)', r.stdout)
    return m.group(1).split() if m else []

def start_partitions():
    t.send('M'); t.send(ENTER)          # M: filesystems and mount points
    t.expect('Are you done making partitions', 60)
    t.send(ENTER)
    t.expect('Partition Selection Menu', 60)

def pick(dev, fs, mnt, clean=True):
    """assign() for a device that step M must list; clean=False keeps the
    filesystem that is there"""
    t.choose(dev)
    filesystem(fs, mnt, clean)

def pick_boot():
    if 'boot' in parts:
        pick(parts['boot'], 'vfat' if uefi else 'ext4', '/boot')

def assign(dev, fs, mnt):
    """In the Partition Selection Menu: format /dev/DEV as FS and mount it
    at MNT. The installer read the disks before they were partitioned, so
    the device goes in through "New", which takes any device node"""
    t.send('N'); t.send(ENTER)
    t.expect('Enter special device node', 60)
    t.send(dev + ENTER)                 # after the given "/dev/"
    filesystem(fs, mnt)

def filesystem(fs, mnt, clean=True):
    t.expect('Filesystem Selection Menu', 60)
    t.choose(fs)
    t.expect('Select a mount point', 60)
    t.choose(mnt)
    t.expect('Formatting it will destroy', 60)
    if clean:
        t.send(TAB)                     # yes (the default is no)
    t.send(ENTER)
    if clean and fs.startswith('ext'):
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

# ------------------------------------------------------- passphrase at boot
# systemd's question is "Please enter passphrase for disk NAME (crypt0):"
QUESTION = 'enter passphrase for'

def serial_passphrase():
    if t.expect([QUESTION, 'login:'], 600) != QUESTION:
        die("the system started without asking for the passphrase")
    t.send(passphrase + '\r')
    print("driver: %4ds entered the passphrase on the serial console" % (time.time() - START), flush=True)

SECOND = "the passphrase was asked for a second time (it was wrong, or another device asks for its own)"

def monitor(command):
    """Run a monitor command: did it work, and what it said. qm monitor exits
    0 on an error too and writes it to stderr"""
    r = subprocess.run(['bash', '-c', env['MONITOR'], 'monitor', command], capture_output=True, text=True)
    said = (r.stdout + r.stderr).strip()
    return r.returncode == 0 and not re.search(r'\berror\b', said, re.I), said

def sendkey(key):
    # never again after an error: the key may have arrived
    ok, said = monitor('sendkey ' + key)
    if not ok:
        die("the monitor command 'sendkey %s' failed: %s" % (key, said[-600:]))

def installed():
    """Does the guest agent of the installed system answer?"""
    return subprocess.run(['bash', '-c', env['INSTALLED']], stdin=subprocess.DEVNULL,
                          capture_output=True).returncode == 0

def key_name(c):
    if 'a' <= c <= 'z' or '0' <= c <= '9':
        return c
    die("can't type '%s' with sendkey: use lower case letters and digits" % c)

fonts = []                          # those found, for the log

def questions(ppm):
    """The passphrase questions in a screenshot of a text console: for each,
    whether something was typed (a row of equal characters, asterisks or bullets).

    There is no text to read, only pixels, and the font isn't known. But equal
    characters have equal pixels: find the cells that are equal and different
    in the same places as the letters of "passphrase for ". That pattern is
    too particular for another text to have it."""
    text = 'passphrase for '
    m = re.match(rb'P6\s+(\d+)\s+(\d+)\s+255\s', ppm)
    if not m or len(ppm) < m.end() + int(m.group(1)) * int(m.group(2)) * 3:
        raise ValueError('not a whole PPM image')
    width, height, pixels = int(m.group(1)), int(m.group(2)), ppm[m.end():]
    first = [text.index(c) for c in text]
    for w, h in ((8, 16), (16, 32), (9, 16), (8, 14), (8, 8), (12, 24), (12, 22), (10, 18)):
        found = []
        for y in range(0, height - h + 1, h):
            lines = [pixels[(y + n) * width * 3:(y + n + 1) * width * 3] for n in range(h)]
            if all(line == line[:3] * width for line in lines):
                continue                # an empty row
            cells = [b''.join(line[x:x + w * 3] for line in lines) for x in range(0, (width - w + 1) * 3, w * 3)]
            blank = [cell == cell[:3] * (w * h) for cell in cells]
            for x in range(len(cells) - len(text) + 1):
                part = cells[x:x + len(text)]
                if ([part.index(c) for c in part] == first and
                        [blank[x + n] for n in range(len(text))] == [c == ' ' for c in text]):
                    rest = range(x + len(text), len(cells) - 3)
                    found.append(any(not blank[n] and cells[n] == cells[n + 1] == cells[n + 2] == cells[n + 3]
                                     for n in rest))
                    break
        if found:
            if (w, h) not in fonts:
                fonts.append((w, h))
                print("driver: the VGA console has a %dx%d font" % (w, h), flush=True)
            return found
    return []

def vga_questions(folder):
    path = os.path.join(folder, 'screen.ppm')
    for _ in range(3):                  # the monitor can be slow to answer
        if os.path.exists(path):
            os.unlink(path)
        ok, said = monitor('screendump ' + path)
        for _ in range(10 if ok else 0):    # until all of it is written
            try:
                with open(path, 'rb') as f:
                    return questions(f.read())
            except (OSError, ValueError):
                t._read(0.2)
        t._read(1)
    die("no screenshot of the VGA console: " + (said[-600:] or 'screendump wrote nothing'))

def vga_passphrase(folder):
    """Type the passphrase at the question on the VGA console, once, and watch
    for another question until the system is up"""
    deadline = time.time() + 600
    n = 0
    while not vga_questions(folder):
        n += 1
        # The live system can't be meant: INSTALLED tells them apart
        if n % 5 == 0 and installed():
            die("the system started without asking for the passphrase")
        if time.time() > deadline:
            die("no question for the passphrase on the VGA console after 10 minutes")
        t._read(1)
    print("driver: %4ds the VGA console asks for the passphrase" % (time.time() - START), flush=True)
    time.sleep(1)
    for c in passphrase:
        sendkey(key_name(c))
        time.sleep(0.1)
    sendkey('ret')
    print("driver: %4ds typed the passphrase on the VGA console" % (time.time() - START), flush=True)
    typed, echoed, waiting = time.time(), False, 0
    while not installed():
        shown = vga_questions(folder)
        echoed = echoed or any(shown)
        # a question without asterisks waits. Several times in a row, as the
        # keys may still be on their way. When no asterisks were ever seen, a
        # message may have covered them: give the boot time to finish
        waiting = waiting + 1 if not all(shown) else 0
        if waiting >= 3 and time.time() - typed > (8 if echoed else 120):
            die(SECOND if echoed else "the VGA console still asks for the passphrase: "
                "the keys didn't arrive, or it asks for a second time")
        if time.time() - typed > 600:
            die("the system isn't up 10 minutes after the passphrase was typed")
        t._read(2)

def unlock():
    if env['LOADER'] == 'systemd':
        folder = tempfile.mkdtemp(prefix='test-install-screen-')
        try:
            vga_passphrase(folder)
        finally:
            shutil.rmtree(folder, ignore_errors=True)
    else:
        serial_passphrase()
        start = time.time()
        while not installed():
            if QUESTION in t.text[t.pos:]:
                die(SECOND)
            if time.time() - start > 600:
                die("the system isn't up 10 minutes after the passphrase was entered")
            t._read(2)
    print("driver: %4ds the system is up after one question for the passphrase" % (time.time() - START), flush=True)

def drive(sock_path, log_path, phase):
    global t
    t = Term(sock_path, log_path)
    if phase == 'install':
        t.unwanted = [u for u in UNWANTED if scenario != 'home' or u != 'Swap is not encrypted']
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
        elif scenario:
            {'home': home, 'keep': keep}[scenario]()
        else:
            guided()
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
        if scenario == 'home':
            # the swap file is on the plain /, while /home is encrypted
            t.see('Swap is not encrypted', fail=('You should now be ready', 'will not boot'))
            t.press('Yes')                  # the default is no
        t.expect('You should now be ready', 60, ('will not boot',))
        t.unwanted = UNWANTED               # not a second time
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
            r = subprocess.run(['bash', '-c', env['RAID_FIX']], capture_output=True, text=True)
            print("driver: made partition 1 BIOS boot: " + (r.stdout.strip() or r.stderr.strip()), flush=True)
            if r.returncode != 0:
                die("fixing the partition types through the guest agent failed")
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
        print("driver: installation done, rebooting (terminal codes seen: %s)" % ' '.join(sorted(t.screen.codes)), flush=True)

    elif phase == 'capture':
        # record the console into the log until killed
        while True:
            t._read(5)

    elif phase == 'unlock':
        unlock()

    elif phase == 'login':
        if passphrase:
            serial_passphrase()
            if t.expect(['login:', QUESTION], 600) == QUESTION:
                die(SECOND)
        else:
            t.expect('login:', 600)
        t.send('root' + ENTER)
        t.expect('Password:', 60)
        t.send(password + ENTER)
        # The marker is split in the command line, so that the echo of the
        # typed command doesn't match.
        t.send("echo LOGIN''OK" + ENTER)
        t.expect(['LOGINOK', 'Login incorrect'], 60)
        if 'Login incorrect' in t.text[max(0, t.pos - 20):t.pos]:
            die("root login failed")
        # password hashes and root's home must not be readable by others
        t.send("[ $(stat -c %a /etc/shadow) = 600 ] && [ $(stat -c %a /root) = 700 ]"
               " && echo PERMS''OK || { stat -c '%a %n' /etc/shadow /root; echo PERMS''BAD; }" + ENTER)
        if t.expect(['PERMSOK', 'PERMSBAD'], 60) == 'PERMSBAD':
            die("/etc/shadow or /root has the wrong mode")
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
