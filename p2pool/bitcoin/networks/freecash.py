import os
import platform

from twisted.internet import defer

from .. import data, helper
from p2pool.util import pack


P2P_PREFIX = 'e8f4f3e5'.decode('hex')
P2P_PORT = 8333
ADDRESS_VERSION = 35
RPC_PORT = 8332
RPC_CHECK = defer.inlineCallbacks(lambda bitcoind: defer.returnValue(
            # (yield helper.check_genesis_block(bitcoind, '000000000019d6689c085ae165831e934ff763ae46a2a6c172b3f1b60a8ce26f')) and
            (yield bitcoind.rpc_getblockchaininfo())['chain'] != 'test'
        ))
SUBSIDY_FUNC = lambda height: 50*100000000 >> (height + 1)//210000
POW_FUNC = data.hash256
BLOCK_PERIOD = 600 # s
SYMBOL = 'FCH'
CONF_FILE_FUNC = lambda: os.path.join(os.path.join(os.environ['APPDATA'], 'Freecash') if platform.system() == 'Windows' else os.path.expanduser('~/Library/Application Support/Freecash/') if platform.system() == 'Darwin' else os.path.expanduser('~/.freecash'), 'freecash.conf')
BLOCK_EXPLORER_URL_PREFIX = 'https://freecash.info/block/'
ADDRESS_EXPLORER_URL_PREFIX = 'https://freecash.info/address/'
TX_EXPLORER_URL_PREFIX = 'https://freecash.info/tx/'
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
DUMB_SCRYPT_DIFF = 1
DUST_THRESHOLD = 0.001e8
