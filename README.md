# Freecash p2pool

## New Ubuntu machine

Run this as a normal user that can use sudo. It installs Docker, loads the Freecash 1.0.5 node (the C++ client), builds p2pool, writes a random RPC username and password, and starts both. After a reboot they start again. Existing block data in `~/fc_data` is kept.

To use the [Rust node](#with-the-rust-node) instead, do not run this script: it always installs the C++ node.

A new machine does not need a git clone first. Download the installer and run it. The script clones p2pool itself.

```shell
curl -fL -o install-freecash-stack.sh https://raw.githubusercontent.com/nobodyoffc/p2pool/master/install-freecash-stack.sh
bash install-freecash-stack.sh
```

If `curl` is not installed yet: `sudo apt-get update && sudo apt-get install -y curl`

The script asks for the payout address and the node IP. Share difficulty is asked after the node is up. Press Enter there to let it follow the network. If a download fails, it asks for a local path or another URL instead of exiting.

Stats page: `http://<pool-ip>:9667/`

While the share chain is shorter than 10, the page says statistics are not ready yet.

## Machine changed place or owner

```shell
bash reconfigure-freecash-stack.sh
```

The prompts show the current payout address, node IP, and share difficulty. Press Enter to keep each one, or type a new value. The detected IP is shown next to the configured IP, which matters after the machine moves.

RPC username and password are kept unless you type `yes`. Other programs may be using them, so they are not replaced automatically.

Block data is not deleted. The node restarts only when the RPC credentials change. p2pool is recreated when the payout address or node IP changes, because those values are part of the container command. A plain `docker restart` does not change them.

## Share difficulty

Worker shares are clipped to an easiest difficulty of about 1000 per TH/s of Freecash hashrate. At 50 TH/s that is about 50000. p2pool follows the node:

```
easy_diff ≈ networkhashps / 1e9
```

The fallback, used before the node has reported a hashrate, is 50000. To pin a value, add this to `fc.conf` and restart p2pool:

```
sanetargetdiff=50000
```

`FCH_SANE_TARGET_DIFF` does the same thing. While the node is still syncing, a suggested number is too low, so leave it automatic unless you intend to pin it.

## Connecting miners

Point the miners at the machine that runs p2pool:

| Network | Miner address |
|---|---|
| mainnet | `stratum+tcp://<pool-ip>:9667` |
| testnet | `stratum+tcp://<pool-ip>:19667` |

Any username and password work. The username does not decide who is paid: the miner's reward of a block goes to `payout_address`.

Miners never connect to the node, so they need no access to its RPC. Give the pool machine a fixed IP in your router, or the miners lose the pool when it changes.

## Running p2pool by hand

You need a synchronized Freecash node with at least one peer.

Build the image once. Debian Stretch has moved to archive.debian.org, and the Dockerfile points apt there before installing Twisted.

```shell
git clone https://github.com/nobodyoffc/p2pool
cd p2pool
docker build -t freecash/p2pool:0.1.snapshot .
cp fc.conf.sample fc.conf
```

1. In `fc.conf`, set the same `rpcuser` and `rpcpassword` as in the node's `freecash.conf`. Add `rpcport` if the node does not use the default, 8332 on mainnet and 18332 on testnet. This file holds the password and is not part of the repository.
2. In `run_docker.sh`, set `payout_address` to your own address and `fc_node_ip` to the address where the node accepts RPC. It cannot be `127.0.0.1` or `localhost`: inside the container, that is the container itself.

```shell
./run_docker.sh mainnet                 # or testnet
docker logs -n 50 -f freecash_p2pool    # view the log
docker logs freecash_p2pool > fc_p2pool.log 2>&1    # save it to a file
./stop_docker.sh                        # stop p2pool and remove the container
```

The log should show `...success!` for the RPC and for the P2P connection. Docker starts p2pool again after a reboot, if Docker itself is enabled.

### After an update or a change of settings

A container keeps the options it was created with. When `run_docker.sh` changed, by you or by a `git pull`, create the container again, on the same network as before:

```shell
./stop_docker.sh
./run_docker.sh mainnet                 # on testnet: ./run_docker.sh testnet
```

If only `fc.conf` or the p2pool code changed, `docker restart freecash_p2pool` is enough, because the container uses the files of this folder.

Containers created before the scripts had `--no-bugreport` still send [error reports](#error-reports). A restart does not change that, so create them again. First check that `payout_address` and `fc_node_ip` in `run_docker.sh` are yours.

To see whether a container has the option:

```shell
docker inspect -f '{{.Args}}' freecash_p2pool | grep -e --no-bugreport
```

### With the Rust node

The Rust node listens for RPC only on `127.0.0.1` by default, which a container cannot reach. With the node and p2pool on the same Linux machine, put this in `~/.freecash-rust/freecash.conf` and restart the node:

```ini
rpcuser=<user>
rpcpassword=<long random password>
rpcport=8332
rpcbind=172.17.0.1
rpcallowip=172.17.0.0/16
```

On testnet, add `testnet=1` and use `rpcport=18332`.

Then set `fc_node_ip=172.17.0.1` in `run_docker.sh`. `172.17.0.1` is Docker's usual address on the host. Check yours with `ip addr show docker0`. Docker must run before the node starts.

If p2pool runs on another machine, use the node's LAN address for `rpcbind` and `fc_node_ip`, and the pool machine's address for `rpcallowip`.

RPC is not encrypted. Keep its port closed to the internet.

### If p2pool does not connect to the node

| Log | Cause |
|---|---|
| `Connection was refused` | Nothing listens at `fc_node_ip` and the RPC port. Check that the node runs, and compare with `sudo ss -ltnp \| grep 8332` (testnet: 18332) |
| `401 Unauthorized` | `rpcuser` or `rpcpassword` in `fc.conf` differs from the node's |
| `403 Forbidden` | The node's `rpcallowip` does not include p2pool's address |
| `Freecash version too old` | Update the node |
| RPC succeeds, P2P is `taking a while` | The node's port 8333 (testnet: 18333) is not reachable, or its connection slots are full |

`Block submittal result: False (u'duplicate')` after a found block is harmless, because p2pool submits each block twice. Any other reason means that the node rejected the block.

## Error reports

p2pool can send its errors to the website of its original author. The scripts here turn that off with `--no-bugreport`. Add it yourself if you start `run_p2pool.py` in another way.

## Origin and license

This is a fork of [caisirius/p2pool](https://github.com/caisirius/p2pool), based on P2Pool by Forrest Voight. See the [P2Pool wiki](https://en.bitcoin.it/wiki/P2Pool) for how it works. License: [GPL version 3](COPYING).
