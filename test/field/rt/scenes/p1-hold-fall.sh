#!/bin/bash
# Scene: the plant VM runs the cart-pole at 1 kHz; the controller is a pod
# on the node. 20 s held, then the controller pod is deleted mid-run.
source /work/field-rt/scripts/lib.sh
export KUBECONFIG=$SCENE_KUBECONFIG
k() { kubectl --request-timeout=20s "$@"; }
show k -n rt-field get pod p1-ctl -o wide
show k -n rt-field logs p1-ctl --tail=1
echo '# plant: 1 kHz cart-pole, the controller answers over UDP'
show gssh plant 'sudo taskset -c 1 /tmp/p1 plant --peer 10.79.0.11 --rate 1000 --duration 20 --show --out /tmp/hold.json'
echo; echo '# the same, and the controller pod is deleted 10 s in'
( sleep 12; kubectl --request-timeout=20s -n rt-field delete pod p1-ctl --grace-period=0 >/dev/null 2>&1 ) &
show gssh plant 'sudo taskset -c 1 /tmp/p1 plant --peer 10.79.0.11 --rate 1000 --duration 25 --show --out /tmp/fall.json'
echo
show k -n rt-field get pod p1-ctl
