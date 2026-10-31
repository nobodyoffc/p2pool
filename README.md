# Freecash p2pool

## New Ubuntu machine

Run this as a normal user that can use sudo. It installs Docker, loads the Freecash 1.0.5 node, builds p2pool, writes a random RPC username and password, and starts both. After a reboot they start again. Existing block data in `~/fc_data` is kept.

A new machine does not need a git clone first. Download the installer and run it. The script clones p2pool itself.

```shell
curl -fL -o install-freecash-stack.sh https://raw.githubusercontent.com/nobodyoffc/p2pool/freecash-1.2/install-freecash-stack.sh
bash install-freecash-stack.sh
```

If `curl` is not installed yet: `sudo apt-get update && sudo apt-get install -y curl`

The script asks for the payout address and the node IP. Share difficulty is asked after the node is up. Press Enter there to let it follow the network. If a download fails, it asks for a local path or another URL instead of exiting.

Stats page: `http://<node-ip>:9667/`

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

## Running p2pool by hand

First, build the image. Debian Stretch has moved to archive.debian.org, and the Dockerfile points apt there before installing Twisted.

```shell
git clone https://github.com/nobodyoffc/p2pool
cd p2pool
docker build -t freecash/p2pool:0.1.snapshot .
```
cp fc.conf.sample fc.conf

then modify 'fc.conf': type the correct rpcuser and rpcpassword=xxx

modify 'run_docker.sh': modify the payout_address and fc_node_ip

note: fc_node_ip can not be 127.0.0.1 or localhost

start p2pool for mainnet:
```shell
./run_docker.sh mainnet
```

start p2pool for testnet:
```shell
./run_docker.sh testnet
```

if you want to stop p2pool:
```shell
./stop_docker.sh
```

view the log:
```shell
docker logs -n 50 -f freecash_p2pool
```
export log to a local file:
```shell
docker logs freecash_p2pool > fc_p2pool.log
```

`fc.conf` holds the RPC password. It is not part of this repository. Copy `fc.conf.sample` and fill in the same `rpcuser` and `rpcpassword` as the Freecash node.

`./run_docker.sh` starts p2pool with `--restart unless-stopped`, so Docker brings it back after a reboot when Docker itself is enabled. Edit `payout_address` and `fc_node_ip` in that script before using it. `fc_node_ip` cannot be `127.0.0.1` when p2pool runs in a bridge container.

# Requirements:

Generic:
* Bitcoin >=0.11.1
* Python >=2.6
* Twisted >=10.0.0
* python-argparse (for Python =2.6)

Linux:
* sudo apt-get install python-zope.interface python-twisted python-twisted-web
* sudo apt-get install python-argparse # if on Python 2.6

Windows:
* Install [Python 2.7](http://www.python.org/getit/)
* Install [Twisted](http://twistedmatrix.com/trac/wiki/Downloads)
* Install [Zope.Interface](http://pypi.python.org/pypi/zope.interface/3.8.0)
* Install [python win32 api](http://sourceforge.net/projects/pywin32/files/pywin32/Build%20218/)
* Install [python win32 api wmi wrapper](https://pypi.python.org/pypi/WMI/#downloads)
* Unzip the files into C:\Python27\Lib\site-packages

Running P2Pool:
-------------------------
To use P2Pool, you must be running your own local bitcoind. For standard
configurations, using P2Pool should be as simple as:

    python run_p2pool.py

Then run your miner program, connecting to 127.0.0.1 on port 9332 with any
username and password.

If you are behind a NAT, you should enable TCP port forwarding on your
router. Forward port 9333 to the host running P2Pool.

Run for additional options.

    python run_p2pool.py --help

Donations towards further development:
-------------------------
    1HNeqi3pJRNvXybNX4FKzZgYJsdTSqJTbk

Official wiki:
-------------------------
https://en.bitcoin.it/wiki/P2Pool

Alternate web frontend:
-------------------------
* https://github.com/hardcpp/P2PoolExtendedFrontEnd

Notes for Litecoin:
=========================
Requirements:
-------------------------
In order to run P2Pool with the Litecoin network, you would need to build and install the
ltc_scrypt module that includes the scrypt proof of work code that Litecoin uses for hashes.

Linux:

    cd litecoin_scrypt
    sudo python setup.py install

Windows (mingw):
* Install MinGW: http://www.mingw.org/wiki/Getting_Started
* Install Python 2.7: http://www.python.org/getit/

In bash type this:

    cd litecoin_scrypt
    C:\Python27\python.exe setup.py build --compile=mingw32 install

Windows (Microsoft Visual C++)
* Open visual studio console

In bash type this:

    SET VS90COMNTOOLS=%VS110COMNTOOLS%	           # For visual c++ 2012
    SET VS90COMNTOOLS=%VS100COMNTOOLS%             # For visual c++ 2010
    cd litecoin_scrypt
    C:\Python27\python.exe setup.py build --compile=mingw32 install
	
If you run into an error with unrecognized command line option '-mno-cygwin', see this:
http://stackoverflow.com/questions/6034390/compiling-with-cython-and-mingw-produces-gcc-error-unrecognized-command-line-o

Running P2Pool:
-------------------------
Run P2Pool with the "--net litecoin" option.
Run your miner program, connecting to 127.0.0.1 on port 9327.
Forward port 9338 to the host running P2Pool.

Litecoin's use of ports 9333 and 9332 conflicts with P2Pool running on
the Bitcoin network. To avoid problems, add these lines to litecoin.conf
and restart litecoind:

    rpcport=10332
    port=10333

Sponsors:
-------------------------

Thanks to:
* The Bitcoin Foundation for its generous support of P2Pool
* The Litecoin Project for its generous donations to P2Pool
 
License:
-------------------------

[Available here](COPYING)


