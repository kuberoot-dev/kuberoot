#!/bin/bash
# P2: KickCAT's EtherCAT network simulator (the slave side, on the plant)
# and masters for the DUT: KickCAT's easycat example and SOEM's ec_sample.
# KickCAT builds with Conan (its documented path), in a venv.
set -uo pipefail
S=/work/src/tools; mkdir -p "$S" /work/field-rt/bin
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq cmake g++ python3-venv git >/dev/null
cd "$S"
[ -d KickCAT ] || git clone -q --depth 1 https://github.com/leducp/KickCAT.git
[ -d SOEM ] || git clone -q --depth 1 https://github.com/OpenEtherCATsociety/SOEM.git
python3 -m venv /work/src/tools/conan-venv >/dev/null 2>&1 || apt-get install -y -qq python3-venv >/dev/null
. /work/src/tools/conan-venv/bin/activate
python -m pip install -q 'conan>=2.10'
conan profile detect --exist-ok >/dev/null 2>&1
cd "$S/KickCAT"
./scripts/setup_build.sh build > /work/field-rt/logs/kickcat-setup.log 2>&1 || { tail -20 /work/field-rt/logs/kickcat-setup.log; exit 1; }
make -C build -j6 network_simulator easycat_example > /work/field-rt/logs/kickcat-make.log 2>&1 || { tail -20 /work/field-rt/logs/kickcat-make.log; exit 1; }
install -m 0755 build/simulation/network_simulator build/examples/master/easycat/easycat_example /work/field-rt/bin/
mkdir -p /work/field-rt/ethercat && cp -a simulation/slave_configs examples /work/field-rt/ethercat/ 2>/dev/null
cd "$S/SOEM"
cmake -S . -B build -DBUILD_SHARED_LIBS=OFF -DSOEM_BUILD_SAMPLES=ON -DCMAKE_EXE_LINKER_FLAGS=-static > /work/field-rt/logs/soem.log 2>&1 && cmake --build build -j6 >> /work/field-rt/logs/soem.log 2>&1
install -m 0755 build/samples/ec_sample/ec_sample build/samples/slaveinfo/slaveinfo /work/field-rt/bin/ 2>/dev/null
ls -la /work/field-rt/bin
# P2's measuring master (p2/make-master.py) on SOEM's static library.
python3 "$(dirname "$0")/p2/make-master.py" "$S/SOEM/samples/ec_sample/ec_sample.c" /work/src/tools/ecat_master.c
gcc -O2 -static -I"$S/SOEM/include" -I"$S/SOEM/build/include" -I"$S/SOEM/osal" -I"$S/SOEM/osal/linux" -I"$S/SOEM/oshw/linux" \
  -o /work/field-rt/bin/ecat_master /work/src/tools/ecat_master.c "$S/SOEM/build/libsoem.a" -lpthread -lrt
ls -la /work/field-rt/bin/ecat_master
