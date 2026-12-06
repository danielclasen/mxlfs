#!/bin/sh
# A flow's files do not shrink: in a flow directory, in the scaffold
# libmxl builds one in, and in grains/, truncate to a smaller size and
# an O_TRUNC open fail with EPERM, also for root, while growing passes.
# A file opened there, or refused a shrink there, keeps that through a
# hard link or a move out of the flow. A libmxl writer and reader run on
# through a refused truncate. Outside a flow nothing changes, and a flow
# can still be removed. Runs as root under dev/vm.sh or dev/host.sh.
set -eu
mnt=/tmp/flowsize
h=tools/harness
# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

size() { stat -c %s "$1"; }
eperm() { "$@" 2>&1 | grep -q 'Operation not permitted'; }

mkdir -p $mnt
mount -t mxlfs ${MXLFS_OPTS:+-o $MXLFS_OPTS} mxlfs $mnt
tmp=$mnt/.mxl-tmp-flowsize
f=$mnt/5fbec3b1-1b0f-417d-9059-8b94a47197ed.mxl-flow
mkdir -p $tmp/grains
: > $tmp/access
echo '{}' > $tmp/flow_def.json
check "a scaffold's files grow from 0" \
  'fallocate -l 4096 $tmp/data && truncate -s 8192 $tmp/data && fallocate -l 8192 $tmp/grains/data.0'
fallocate -l 8192 $tmp/grains/data.1
check "a scaffold's files do not shrink" 'eperm truncate -s 4096 $tmp/data && [ "$(size $tmp/data)" = 8192 ]'
# An open in the scaffold marked data.1 (fallocate's, and the fd's own).
# The fd is held across the rename that publishes the flow, as a writer
# holds one, and the file then moves out of the flow; truncate(1) on
# /proc/self/fd/3 reopens the dentry, now outside the flow, so only the
# mark refuses it.
exec 3< $tmp/grains/data.1
mv $tmp $f
mv $f/grains/data.1 $mnt/held
check "a file opened in the scaffold and moved out does not shrink through its fd" \
  'eperm truncate -s 0 /proc/self/fd/3 && [ "$(size $mnt/held)" = 8192 ]'
exec 3<&-

check "truncating a flow's data to 0 fails with EPERM" 'eperm truncate -s 0 $f/data && [ "$(size $f/data)" = 8192 ]'
check "truncating it to a smaller size fails with EPERM" 'eperm truncate -s 1032 $f/data && [ "$(size $f/data)" = 8192 ]'
check "truncating a grain file fails with EPERM" 'eperm truncate -s 0 $f/grains/data.0 && [ "$(size $f/grains/data.0)" = 8192 ]'
check "an O_TRUNC open fails with EPERM" 'eperm sh -c ": > $f/data" && [ "$(size $f/data)" = 8192 ]'
check "truncate to the same size passes" 'truncate -s 8192 $f/data && [ "$(size $f/data)" = 8192 ]'
check "growing a flow's file by truncate and fallocate passes" \
  'truncate -s 12288 $f/data && fallocate -l 16384 $f/data && [ "$(size $f/data)" = 16384 ]'
check "fallocate with KEEP_SIZE passes" 'fallocate -n -l 65536 $f/data && [ "$(size $f/data)" = 16384 ]'
check "an empty file in a flow grows, then does not shrink" \
  'truncate -s 4096 $f/access && eperm truncate -s 0 $f/access && [ "$(size $f/access)" = 4096 ]'
check "a write past the end grows a file" 'echo more >> $f/flow_def.json && [ "$(size $f/flow_def.json)" = 8 ]'

# A continuous flow keeps its ring in channels, beside data.
c=$mnt/0c0c0c0c-0c0c-4c0c-8c0c-0c0c0c0c0c0c.mxl-flow
mkdir $c
fallocate -l 8192 $c/data
fallocate -l 65536 $c/channels
check "a continuous flow's channels file does not shrink" \
  'eperm truncate -s 0 $c/channels && [ "$(size $c/channels)" = 65536 ]'

ln $f/data $mnt/linked
mv $f/grains/data.0 $mnt/moved
check "a hard link outside the flow does not shrink the file" \
  'eperm truncate -s 0 $mnt/linked && [ "$(size $f/data)" = 16384 ]'
check "a file moved out of the flow does not shrink" 'eperm truncate -s 0 $mnt/moved && [ "$(size $mnt/moved)" = 8192 ]'
# Opened in the flow, never shrunk there, then moved or linked out.
fallocate -l 8192 $c/opened
fallocate -l 8192 $c/opened2
mv $c/opened $mnt/out
ln $c/opened2 $mnt/out2
check "a file only opened in a flow does not shrink once moved out" \
  'eperm truncate -s 0 $mnt/out && [ "$(size $mnt/out)" = 8192 ]'
check "a file only opened in a flow does not shrink through a hard link" \
  'eperm truncate -s 0 $mnt/out2 && [ "$(size $c/opened2)" = 8192 ]'

check "outside a flow sizes change as before" \
  'fallocate -l 8192 $mnt/plain && truncate -s 0 $mnt/plain && [ "$(size $mnt/plain)" = 0 ]'
mkdir $mnt/.hidden.mxl-flow
fallocate -l 8192 $mnt/.hidden.mxl-flow/data
check "a directory whose name starts with a dot is no flow" 'truncate -s 0 $mnt/.hidden.mxl-flow/data'
check "a flow is still removed" 'rm -r $f $c && [ ! -e $f ] && [ ! -e $c ]'

# libmxl's writer and reader while root tries to truncate the ring.
domain=$mnt/domain
id=99999999-9999-4999-8999-999999999999
mkdir -p $domain
MEMBERS=1 SECONDS=6 $h writer $domain $id 0 > /tmp/fw.out & w=$!
for _ in $(seq 50); do [ -e $domain/$id.mxl-flow/grains/data.0 ] && break; sleep 0.1; done
SECONDS=4 $h reader $domain $id > /tmp/fr.out 2>&1 & r=$!
sleep 1
refused=0
eperm truncate -s 0 $domain/$id.mxl-flow/data && eperm truncate -s 0 $domain/$id.mxl-flow/grains/data.0 && refused=1
rrc=0; wait $r || rrc=$?
wrc=0; wait $w || wrc=$?
cat /tmp/fr.out
check "a libmxl reader reads on through refused truncates of the ring" \
  '[ $refused = 1 ] && [ $rrc = 0 ] && grep -q " ok=[1-9][0-9]* .* wrong_index=0 torn=0 " /tmp/fr.out'
[ $wrc = 0 ] || cat /tmp/fw.out
check "a libmxl writer writes on through them and exits 0" '[ $wrc = 0 ]'
umount $mnt
check "no report in the kernel log" '! kernel_reports'
echo "fails=$fails"
[ $fails = 0 ]
