from twisted.internet import defer
from twisted.trial import unittest

from p2pool.bitcoin import data as bitcoin_data, helper

REWARD = 2500000000

def make_tx(value):
    # Like every real transaction it needs an input. The parser misreads it otherwise.
    tx_in = dict(previous_output=dict(index=0, hash=value), script='', sequence=None)
    return bitcoin_data.tx_type.pack(dict(version=1, tx_ins=[tx_in], tx_outs=[dict(value=value, script='x')], lock_time=0))

class FakeNode(object):
    def __init__(self, transactions):
        self.transactions = transactions
    
    def rpc_getblock(self, block_hash):
        return defer.succeed(dict(height=1))
    
    def rpc_getblocktemplate(self, param):
        return defer.succeed(dict(
            version=0x20000000,
            previousblockhash='%064x' % (1,),
            transactions=self.transactions,
            coinbaseaux=dict(flags=''),
            coinbasevalue=REWARD + sum(x['fee'] for x in self.transactions),
            coinbasedevreward=dict(value=REWARD, scriptpubkey='51'),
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
        work = yield helper.getwork(FakeNode(txs), True)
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
