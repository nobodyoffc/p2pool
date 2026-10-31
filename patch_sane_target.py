#!/usr/bin/env python3
"""Teach Freecash p2pool to size SANE_TARGET_RANGE from network difficulty."""
import sys
from pathlib import Path

ROOT = Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()

HELPER = '''
# Worker share targets are clipped into SANE_TARGET_RANGE. The second value
# is the easiest allowed share, written as a difficulty. Experience puts that
# near 1000 per TH/s of Freecash hashrate (50 TH/s -> about 50000).
# Freecash proof-of-work spacing is 60 seconds, matching getnetworkhashps:
#   easy_diff ~= difficulty * 2**32 / 60 / 1e9
# Leave this on automatic, or pin it with sanetargetdiff= in the bitcoind
# config passed to p2pool, or with the FCH_SANE_TARGET_DIFF environment variable.
HASHRATE_BLOCK_PERIOD = 60
SANE_TARGET_HARD_DIFF = 10000000000
SANE_TARGET_EASY_DIFF_DEFAULT = 50000

def sane_easy_diff_from_difficulty(difficulty):
    try:
        difficulty = float(difficulty)
    except (TypeError, ValueError):
        return SANE_TARGET_EASY_DIFF_DEFAULT
    if difficulty <= 0:
        return SANE_TARGET_EASY_DIFF_DEFAULT
    easy = int(round(difficulty * 2**32 / HASHRATE_BLOCK_PERIOD / 1e9))
    if easy < 1:
        easy = 1
    if easy > SANE_TARGET_HARD_DIFF:
        easy = SANE_TARGET_HARD_DIFF
    return easy

def sane_target_range_for_easy_diff(easy_diff):
    easy_diff = int(easy_diff)
    if easy_diff < 1:
        easy_diff = 1
    hard = 2**256//2**32//SANE_TARGET_HARD_DIFF - 1
    easy = 2**256//2**32//easy_diff
    if easy < hard:
        easy = hard
    return (hard, easy)

SANE_TARGET_RANGE = sane_target_range_for_easy_diff(SANE_TARGET_EASY_DIFF_DEFAULT)
'''

WORK_OLD = "        target = math.clip(target, self.node.net.PARENT.SANE_TARGET_RANGE)\n"
WORK_NEW = """        sane_range = self.node.net.PARENT.SANE_TARGET_RANGE
        parent = self.node.net.PARENT
        easy_diff = getattr(parent, 'SANE_TARGET_DIFF_OVERRIDE', None)
        if easy_diff is None and hasattr(parent, 'sane_easy_diff_from_difficulty'):
            try:
                difficulty = bitcoin_data.target_to_difficulty(self.node.bitcoind_work.value['bits'].target)
                easy_diff = parent.sane_easy_diff_from_difficulty(difficulty)
            except Exception:
                easy_diff = None
        if easy_diff is not None and hasattr(parent, 'sane_target_range_for_easy_diff'):
            sane_range = parent.sane_target_range_for_easy_diff(easy_diff)
            if getattr(self, '_logged_sane_easy_diff', None) != easy_diff:
                self._logged_sane_easy_diff = easy_diff
                print 'SANE_TARGET easy difficulty: %s' % (easy_diff,)
        target = math.clip(target, sane_range)
"""

MAIN_ANCHOR = """    if args.bitcoind_rpc_username is None:
        args.bitcoind_rpc_username = ''
"""
MAIN_INSERT = """    sane_raw = os.environ.get('FCH_SANE_TARGET_DIFF', '').strip()
    if not sane_raw:
        sane_conf = args.bitcoind_config_path
        if sane_conf and os.path.exists(sane_conf):
            for line in open(sane_conf, 'rb'):
                if '#' in line:
                    line = line[:line.index('#')]
                if '=' not in line:
                    continue
                key, value = line.split('=', 1)
                if key.strip() == 'sanetargetdiff' and value.strip():
                    sane_raw = value.strip()
                    break
    if sane_raw:
        net.PARENT.SANE_TARGET_DIFF_OVERRIDE = int(sane_raw)
        print 'SANE_TARGET easy difficulty pinned to %s' % (sane_raw,)

    if args.bitcoind_rpc_username is None:
        args.bitcoind_rpc_username = ''
"""


def patch(path, old, new, label):
    file_path = ROOT / path
    text = file_path.read_text()
    if new in text or (label == "freecash" and "sane_easy_diff_from_difficulty" in text):
        print("already patched", path)
        return
    if old not in text:
        raise SystemExit("pattern missing in %s" % path)
    file_path.write_text(text.replace(old, new, 1))
    print("patched", path)


def main():
    freecash = ROOT / "p2pool/bitcoin/networks/freecash.py"
    text = freecash.read_text()
    old = "SANE_TARGET_RANGE = (2**256//2**32//10000000000 - 1, 2**256//2**32//50000)\n"
    if "sane_easy_diff_from_difficulty" not in text:
        if old not in text:
            raise SystemExit("SANE_TARGET_RANGE line missing in freecash.py")
        freecash.write_text(text.replace(old, HELPER.lstrip("\n"), 1))
        print("patched", freecash)
    else:
        print("already patched", freecash)
    patch("p2pool/work.py", WORK_OLD, WORK_NEW, "work")
    patch("p2pool/main.py", MAIN_ANCHOR, MAIN_INSERT, "main")


if __name__ == "__main__":
    main()
