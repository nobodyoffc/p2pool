from twisted.internet import defer
from twisted.trial import unittest

from p2pool.bitcoin import data as bitcoin_data, helper

REWARD = 2500000000

def make_tx(value):
    # Like every real transaction it needs an input. The parser misreads it otherwise.
    tx_in = dict(previous_output=dict(index=0, hash=value), script='', sequence=None)
    return bitcoin_data.tx_type.pack(dict(version=1, tx_ins=[tx_in], tx_outs=[dict(value=value, script='x')], lock_time=0))

class FakeNode(object):
    def __init__(self, transactions, coinbasevalue, devreward=REWARD):
        self.coinbasevalue = coinbasevalue
        self.devreward = devreward
        self.transactions = transactions
    
    def rpc_getblock(self, block_hash):
        return defer.succeed(dict(height=1))
    
    def rpc_getblocktemplate(self, param):
        return defer.succeed(dict(
            version=0x20000000,
            previousblockhash='%064x' % (1,),
            transactions=self.transactions,
            coinbaseaux=dict(flags=''),
            coinbasevalue=self.coinbasevalue,
            coinbasedevreward=dict(value=self.devreward, scriptpubkey='51'),
            curtime=1351659940,
            bits='207fffff',
            height=2,
        ))

class Test(unittest.TestCase):
    @defer.inlineCallbacks
    def check(self, entries, used):
        '''entries: (value, fee, depends or None). used: indexes of the transactions that remain'''
        txs = []
        for value, fee, depends in entries:
            tx = dict(data=make_tx(value).encode('hex'), fee=fee)
            if depends is not None:
                tx['depends'] = depends
            txs.append(tx)
        work = yield helper.getwork(FakeNode(txs, REWARD + sum(x[1] for x in entries)), True)
        self.assertEqual(work['transaction_hashes'], [bitcoin_data.hash256(make_tx(entries[i][0])) for i in used])
        self.assertEqual(work['transaction_fees'], [entries[i][1] for i in used])
        self.assertEqual(work['subsidy'], REWARD + sum(entries[i][1] for i in used))
    
    def test_without_depends(self):
        return self.check([(1, 10, None), (2, 200, None)], [0, 1])
    
    def test_empty_depends(self):
        return self.check([(1, 10, []), (2, 200, [])], [0, 1])
    
    def test_fees_of_dependent_transactions_are_not_claimed(self):
        # The dependent transaction comes first, as the order by transaction id allows.
        return self.check([(1, 10, [2]), (2, 200, []), (3, 3000, [])], [1, 2])

    @defer.inlineCallbacks
    def check_unknown_fee(self, fields, reward, devreward):
        parent = dict(data=make_tx(1).encode('hex'), fee=200, depends=[])
        child = dict(fields, data=make_tx(2).encode('hex'), depends=[1])
        other = dict(data=make_tx(3).encode('hex'), depends=[])
        # The template includes 10 for the child and 30 for the other transaction.
        node = FakeNode([parent, child, other], reward + 240, devreward)
        work = yield helper.getwork(node, True)
        self.assertEqual(work['transaction_hashes'], [bitcoin_data.hash256(make_tx(i)) for i in (1, 3)])
        self.assertEqual(work['transaction_fees'], [200, None])
        self.assertEqual(work['base_subsidy'], reward)
        self.assertEqual(work['subsidy'], reward + 200)

    def test_missing_dependent_fee(self):
        return self.check_unknown_fee({}, REWARD, REWARD)

    def test_null_dependent_fee_after_first_halving(self):
        return self.check_unknown_fee(dict(fee=None), 2000000000, 1250000000)

    @defer.inlineCallbacks
    def test_unknown_retained_fee_with_known_dependent_fee(self):
        txs = [dict(data=make_tx(1).encode('hex')), dict(depends=[1], fee=10)]
        work = yield helper.getwork(FakeNode(txs, REWARD + 210), True)
        self.assertEqual(work['transaction_fees'], [None])
        self.assertEqual(work['base_subsidy'], REWARD)
        self.assertEqual(work['subsidy'], REWARD + 200)

    def test_final_freecash_subsidy(self):
        self.assertEqual(helper.freecash_miner_subsidy(REWARD >> 21), 23058428)
