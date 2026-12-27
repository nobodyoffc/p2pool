import random
import unittest

from p2pool import data, networks
from p2pool.bitcoin import data as bitcoin_data
from p2pool.test.util import test_forest
from p2pool.util import forest

def random_bytes(length):
    return ''.join(chr(random.randrange(2**8)) for i in xrange(length))

class Test(unittest.TestCase):
    def test_hashlink1(self):
        for i in xrange(100):
            d = random_bytes(random.randrange(2048))
            x = data.prefix_to_hash_link(d)
            assert data.check_hash_link(x, '') == bitcoin_data.hash256(d)
    
    def test_hashlink2(self):
        for i in xrange(100):
            d = random_bytes(random.randrange(2048))
            d2 = random_bytes(random.randrange(2048))
            x = data.prefix_to_hash_link(d)
            assert data.check_hash_link(x, d2) == bitcoin_data.hash256(d + d2)
    
    def test_hashlink3(self):
        for i in xrange(100):
            d = random_bytes(random.randrange(2048))
            d2 = random_bytes(random.randrange(200))
            d3 = random_bytes(random.randrange(2048))
            x = data.prefix_to_hash_link(d + d2, d2)
            assert data.check_hash_link(x, d3, d2) == bitcoin_data.hash256(d + d2 + d3)
    
    def test_skiplist(self):
        t = forest.Tracker()
        d = data.WeightsSkipList(t)
        for i in xrange(200):
            t.add(test_forest.FakeShare(hash=i, previous_hash=i - 1 if i > 0 else None, new_script=i, share_data=dict(donation=1234), target=2**249))
        for i in xrange(200):
            a = random.randrange(200)
            d(a, random.randrange(a + 1), 1000000*65535)[1]
    
    def make_txs(self, parents, size):
        # parents: name -> names of the transactions that it spends
        txs, hashes = {}, {}
        def add(name):
            if name not in hashes:
                tx_ins = [dict(previous_output=dict(hash=add(parent), index=0), script='', sequence=None) for parent in parents[name]]
                tx_ins.append(dict(previous_output=dict(hash=2**255 + len(hashes), index=0), script='', sequence=None))
                tx = dict(version=1, tx_ins=tx_ins, tx_outs=[dict(value=1, script='x'*size)], lock_time=0)
                hashes[name] = bitcoin_data.hash256(bitcoin_data.tx_type.pack(tx))
                txs[hashes[name]] = tx
            return hashes[name]
        for name in parents:
            add(name)
        return txs, hashes
    
    def generate(self, txs, desired):
        # desired: (hash, fee)
        net = networks.nets['freecash']
        share_info, gentx, other, get_share = data.NewShare.generate_transaction(
            tracker=data.OkayTracker(net),
            share_data=dict(previous_share_hash=None, coinbase='test', nonce=0, pubkey_hash=1,
                subsidy=10**9 + sum(fee for h, fee in desired), devreward_value=1, devreward_scriptpubkey='51',
                donation=0, stale_info=None, desired_version=17),
            block_target=2**255, desired_timestamp=1600000000, desired_target=2**255,
            ref_merkle_link=dict(branch=[], index=0),
            desired_other_transaction_hashes_and_fees=desired, net=net, known_txs=txs)
        self.assertEqual(share_info['new_transaction_hashes'], other)
        self.assertEqual(share_info['transaction_hash_refs'], [x for i in xrange(len(other)) for x in (0, i)])
        return other, share_info['share_data']['subsidy'] - 10**9
    
    def test_child_is_left_out_with_its_parent(self):
        # c spends b, b spends a. Only four of these transactions fit, so a is cut.
        txs, h = self.make_txs(dict(a='', b='a', c='b', d='', e='d'), data.NewShare.MAX_NEW_TXS_SIZE*9//40)
        desired = [(h['c'], 1), (h['e'], 10), (h['b'], 100), (h['d'], 1000), (h['a'], 10000)]
        self.assertEqual(self.generate(txs, desired), ([h['e'], h['d']], 1010))
    
    def test_children_stay_when_everything_fits(self):
        txs, h = self.make_txs(dict(a='', b='a', c='b'), 100)
        desired = [(h['c'], 1), (h['b'], 10), (h['a'], 100)]
        self.assertEqual(self.generate(txs, desired), ([h['c'], h['b'], h['a']], 111))
