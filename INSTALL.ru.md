# Установка kuberoot

[Что такое kuberoot](README.ru.md)

Здесь описана установка двух программ. **kuberoot** — семейство небольших дистрибутивов Kubernetes, каждый из которых представляет собой законченную систему и загружается на отдельной машине. **kubepkg** — менеджер пакетов, который добавляют в уже работающий кластер Kubernetes.

## Что можно установить

| Приложение | Что вы получите | Cozystack | Любой Kubernetes | Свой компьютер |
|---|---|---|---|---|
| kuberoot | Новый кластер Kubernetes на выбранном дистрибутиве: виртуальные машины загружаются с его образа | да | да, если есть KubeVirt | да, в виртуальной машине |
| kubepkg | Менеджер пакетов, который до изменения показывает, что он изменит, и умеет возвращать прежнее состояние | да, в кластере, заказанном там же | да | с помощью kind |
| kuberoot Handbook | Эта документация в виде сайта | да | да | [на сайте](https://kuberoot-dev.github.io/kuberoot/handbook/) |
| kuberoot Lab | Пять упражнений в браузере, в которых работает код обоих проектов | да | да | [на сайте](https://kuberoot-dev.github.io/kuberoot/lab/) |
| kuberoot Workbench | Кластер, документация и упражнения одним заказом | да | нет: ему нужны Flux и каталог Cozystack; установите три приложения по отдельности | нет |

Установка на физический компьютер описана в разделе [«На физическом компьютере»](#на-физическом-компьютере).

## В Cozystack

### Что понадобится

- Cozystack 1.7.1 или новее: начиная с этого релиза `cozypkg` проверяет подпись репозитория.
- Для подключения каталога — права администратора кластера Cozystack и команда `flux`, которую вызывает `cozypkg`. Как её установить, написано в [документации Flux](https://fluxcd.io/flux/installation/#install-the-flux-cli). Чтобы заказать приложение, нужен kubeconfig тенанта или роль `super-admin` в нём. Роли `admin` доступны только приложения из состава Cozystack.
- Для кластера kuberoot — виртуальные машины в Cozystack. Каждая нода запрашивает 1 ГиБ памяти, если не изменить `memoryRequest`, и может занять до 4 ГиБ. Тома нодам не нужны, пока вы не выберете класс хранения: без него их диски лежат на том хосте, где работает машина, и занимают не больше 20 ГиБ на ноду.
- Для дистрибутивов `hypervisor` и `workstation` — хосты, на которых разрешена вложенная виртуализация.
- Для kubepkg — кластер, заказанный в том же тенанте как приложение **Kubernetes** из состава Cozystack.

### Как получить cozypkg

Linux, amd64 (для arm64 замените `amd64` во всех именах):

```bash
curl -fsSLO https://github.com/cozystack/cozystack/releases/download/v1.8.1/cozypkg-linux-amd64.tar.gz
curl -fsSLO https://github.com/cozystack/cozystack/releases/download/v1.8.1/cozypkg-checksums.txt
sha256sum --check --ignore-missing cozypkg-checksums.txt
tar -xzf cozypkg-linux-amd64.tar.gz cozypkg
sudo install cozypkg /usr/local/bin/
```

macOS на процессоре Apple (для Intel замените `arm64` на `amd64`):

```bash
curl -fsSLO https://github.com/cozystack/cozystack/releases/download/v1.8.1/cozypkg-darwin-arm64.tar.gz
curl -fsSLO https://github.com/cozystack/cozystack/releases/download/v1.8.1/cozypkg-checksums.txt
shasum -a 256 --check --ignore-missing cozypkg-checksums.txt
tar -xzf cozypkg-darwin-arm64.tar.gz cozypkg
sudo install cozypkg /usr/local/bin/
```

### Администратору: подключить репозиторий

```bash
cozypkg tap oci://ghcr.io/kuberoot-dev/kuberoot/catalog:v0.1.0
```

Эта команда регистрирует репозиторий и ничего не устанавливает. Чтобы приложения появились в каталоге, создайте объект `Package`:

```bash
kubectl apply -f - <<'EOF'
apiVersion: cozystack.io/v1alpha1
kind: Package
metadata:
  name: kuberoot.apps
spec:
  variant: default
EOF
```

Команда `cozypkg add kuberoot.apps` создаёт такой же `Package`, но спрашивает в терминале, какой вариант выбрать. Вариант один, поэтому достаточно нажать Enter:

```
PackageSource: kuberoot.apps
Available variants:
  1. default
Select variant [1]:
```

`cozypkg` 1.8.1 может спросить и о пакетах самой платформы, которые этому каталогу не нужны, например о `cozystack.keycloak`, и по нажатию Enter установит их. Если вы увидели такой вопрос, нажмите Ctrl-C: до последнего ответа ничего не создаётся. С манифестом `Package` вопросов не будет.

Приложения готовы к заказу, когда эта команда показывает пять строк:

```bash
kubectl get applicationdefinitions | grep -E 'kuberoot|kubepkg'
```

После этого API-сервер Cozystack перезапускается, чтобы узнать о новых видах объектов; это занимает до трёх минут. Пока он не закончил, заказ может получить ответ `no matches for kind`. Дождитесь окончания:

```bash
until kubectl api-resources --api-group=apps.cozystack.io 2>/dev/null | grep kuberoot; do sleep 5; done
kubectl -n cozy-system rollout status deployment/cozystack-api
```

### Тенанту: заказать кластер

Откройте в панели управления раздел каталога **Kubernetes Distributions**, выберите **kuberoot**, введите имя и нажмите кнопку создания. У всех настроек есть значения по умолчанию, с которыми получается кластер из одной ноды с дистрибутивом `edge`.

То же самое манифестом, для тенанта с именем `example`:

```yaml
apiVersion: apps.cozystack.io/v1alpha1
kind: Kuberoot
metadata:
  name: demo
  namespace: tenant-example
spec:
  distribution: edge
  nodes: 1
```

Кластер готов, когда появился его kubeconfig. С одной нодой это занимает одну-две минуты, с тремя — около четырёх, а на загруженном хосте дольше:

```bash
kubectl -n tenant-example wait tenantsecret/kuberoot-demo-admin-kubeconfig --for=create --timeout=15m
```

### Подключиться к кластеру

Со своего компьютера, через кластер Cozystack:

```bash
kubectl -n tenant-example get tenantsecret kuberoot-demo-admin-kubeconfig -o jsonpath='{.data.admin\.svc}' \
  | base64 -d | sed 's#server: .*#server: https://127.0.0.1:6443#' >kuberoot.conf
kubectl -n tenant-example port-forward deployment/kuberoot-demo-provisioner 6443:6443
```

Чтобы перенаправить порт, здесь и дальше нужны права администратора платформы: ролям тенанта это не разрешено.

В другом терминале:

```bash
kubectl --kubeconfig kuberoot.conf get nodes
```

Поды того же тенанта могут использовать ключ `admin.svc` этого объекта Secret без изменений. Если кластеру нужен собственный внешний адрес, закажите его с `external: true`: тогда в ключе `admin.conf` будет kubeconfig, с которым можно подключиться отовсюду, где этот адрес доступен.

Дистрибутивы и все настройки описаны на странице [kuberoot в Cozystack](marketplace/repos/kuberoot/packages/apps/kuberoot/README.md) (на английском).

### Тенанту: добавить kubepkg в кластер

Если в тенанте есть кластер `apps`, заказанный как приложение **Kubernetes** из состава Cozystack, этот манифест установит в него kubepkg. В кластере kuberoot он есть с самого начала.

```yaml
apiVersion: apps.cozystack.io/v1alpha1
kind: Kubepkg
metadata:
  name: apps
  namespace: tenant-example
spec:
  cluster: apps
```

Что делать дальше, описано на странице [kubepkg в Cozystack](marketplace/repos/kuberoot/packages/apps/kubepkg/README.md) (на английском).

Документация и упражнения получают собственный адрес, если задать им `host`. Без него упражнения можно открыть командой `kubectl -n tenant-example port-forward service/kuberoot-lab-demo 8080:80`, и они будут доступны по адресу http://127.0.0.1:8080/lab/.

### Обновить и удалить

Чтобы обновить каталог, администратор выполняет `cozypkg tap` с новой версией. Работающие кластеры обновляются частично: служебный под, который ими управляет (provisioner), заменяется сразу, а виртуальная машина продолжает работать с того образа, с которого запущена, пока её не перезапустят.

Тенант удаляет заказ в панели управления или командой

```bash
kubectl -n tenant-example delete kuberoots.apps.cozystack.io demo
```

Вместе с заказом удаляются машины с дисками и kubeconfig. Администратор убирает приложения из каталога так:

```bash
cozypkg del kuberoot.apps
cozypkg untap kuberoot.apps
```

Сначала удалите заказы: после отключения каталога ими уже ничто не управляет.

## В любом Kubernetes

### kubepkg

Для kubepkg нужны кластер, в котором вы администратор, и Helm 3.8 или новее.

```bash
helm install kubepkg oci://ghcr.io/kuberoot-dev/charts/kubepkg --version 1.3.1 \
  --namespace kubepkg-system --create-namespace --wait
```

Скачайте команду `kubepkg` для своего компьютера:

```bash
os=$(uname -s | tr '[:upper:]' '[:lower:]')
arch=$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')
curl -fsSLO "https://github.com/kuberoot-dev/kubepkg/releases/download/v1.3.1/kubepkg-${os}-${arch}"
curl -fsSLO https://github.com/kuberoot-dev/kubepkg/releases/download/v1.3.1/SHA256SUMS
sha256sum --check --ignore-missing SHA256SUMS   # on macOS: shasum -a 256 --check --ignore-missing SHA256SUMS
sudo install "kubepkg-${os}-${arch}" /usr/local/bin/kubepkg
```

Подключите к кластеру репозиторий пакетов. Этот репозиторий ведёт сам проект, а его индекс подписан:

```bash
curl -fsSLO https://raw.githubusercontent.com/kuberoot-dev/kubepkg-recipes/main/keys/index.pub
kubepkg repo add main https://kuberoot-dev.github.io/kubepkg-recipes/index.yaml --public-key index.pub
```

Посмотрите, что изменит установка, и затем выполните её:

```bash
kubepkg search cert-manager
kubepkg plan cert-manager
kubepkg install cert-manager --yes
kubepkg list
```

Команда `kubepkg remove cert-manager --yes` удаляет пакет, а `helm uninstall kubepkg --namespace kubepkg-system` — сам kubepkg. Определения ресурсов (CRD) обоих остаются в кластере вместе с теми объектами, которые к этому времени не удалены.

### Кластер kuberoot на KubeVirt

Нода kuberoot — это целая машина, поэтому внутри другого кластера Kubernetes ей нужен [KubeVirt](https://kubevirt.io), который запускает виртуальные машины в подах. На хостах должно быть устройство `/dev/kvm`. Если KubeVirt ещё не установлен, его ставит администратор:

```bash
kubectl apply -f https://github.com/kubevirt/kubevirt/releases/download/v1.9.0/kubevirt-operator.yaml
kubectl apply -f https://github.com/kubevirt/kubevirt/releases/download/v1.9.0/kubevirt-cr.yaml
kubectl -n kubevirt wait kubevirt/kubevirt --for=condition=Available --timeout=15m
```

В кластере, созданном командой kind, нужно разрешить его ноде отвечать на ARP-запросы за поды. Без этой настройки виртуальная машина запускается, но другие поды не могут к ней подключиться. Для кластера с именем `kind`, которое kind даёт по умолчанию:

```bash
docker exec kind-control-plane sysctl -w net.ipv4.conf.all.proxy_arp=1
```

Машина использует адрес своего пода и ищет остальные поды в собственном сегменте сети, а kind подключает каждый под отдельным соединением. Мы проверяли это приложение на kind с такой настройкой. В другом кластере, где трафик между подами маршрутизируется, хостам может понадобиться то же самое.

Дальше достаточно прав в одном пространстве имён:

```bash
helm install demo oci://ghcr.io/kuberoot-dev/charts/kuberoot --version 0.1.0 \
  --namespace kuberoot --create-namespace
kubectl -n kuberoot wait secret/demo-admin-kubeconfig --for=create --timeout=15m
```

Доступ к API кластера:

```bash
kubectl -n kuberoot get secret demo-admin-kubeconfig -o jsonpath='{.data.admin\.svc}' \
  | base64 -d | sed 's#server: .*#server: https://127.0.0.1:6443#' >kuberoot.conf
kubectl -n kuberoot port-forward deployment/demo-provisioner 6443:6443
```

В другом терминале:

```bash
kubectl --kubeconfig kuberoot.conf get nodes
```

API начинает отвечать раньше, чем нода готова, поэтому при первом запросе она может быть в состоянии `NotReady`.

Настройки приложения — это параметры чарта, например `--set distribution=router` или `--set nodes=3`. Для `storageClass` дополнительно нужен [Containerized Data Importer](https://github.com/kubevirt/containerized-data-importer) из проекта KubeVirt; в Cozystack он уже есть. Если KubeVirt нет, загрузите kuberoot [в виртуальной машине на своём компьютере](#на-своём-компьютере).

Документации и упражнениям не нужно ничего, кроме кластера:

```bash
helm install kuberoot-handbook oci://ghcr.io/kuberoot-dev/charts/kuberoot-handbook --version 0.1.0 --namespace kuberoot --create-namespace --wait
helm install kuberoot-lab oci://ghcr.io/kuberoot-dev/charts/kuberoot-lab --version 0.1.0 --namespace kuberoot --wait
kubectl -n kuberoot port-forward service/kuberoot-lab 8080:80
```

После этого упражнения доступны по адресу http://127.0.0.1:8080/lab/.

Команда `helm uninstall demo --namespace kuberoot` удаляет кластер со всем содержимым.

## На своём компьютере

Документация и упражнения [открыты на сайте](https://kuberoot-dev.github.io/kuberoot/). kubepkg работает в любом локальном кластере, например созданном с помощью [kind](https://kind.sigs.k8s.io), и ставится [теми же командами](#kubepkg). Нода kuberoot загружается в виртуальной машине.

### Подготовить загрузочный диск

В Linux на процессоре x86-64:

```bash
VERSION=v0.3.0
for f in SHA256SUMS mkimage-linux-amd64 edge-amd64-{VERSION,vmlinuz.efi,initrd.cpio,rootfs.squashfs,systemd-boot.efi}; do
  curl -fLO --no-progress-meter "https://github.com/kuberoot-dev/kuberoot/releases/download/${VERSION}/${f}"
done
sha256sum --check --ignore-missing SHA256SUMS
mkdir edge
for f in VERSION vmlinuz.efi initrd.cpio rootfs.squashfs systemd-boot.efi; do mv "edge-amd64-${f}" "edge/${f}"; done
install -m 0755 mkimage-linux-amd64 mkimage
./mkimage -artifacts edge -arch amd64 -version "${VERSION#v}" -trust trust -out kuberoot.img
```

На другом компьютере возьмите подходящий `mkimage`: `mkimage-linux-arm64`, `mkimage-darwin-arm64`, `mkimage-darwin-amd64` или `mkimage-windows-amd64.exe`. Если нода будет работать на процессоре Arm, замените `amd64` на `arm64` в именах файлов `edge` и после `-arch`. В macOS контрольные суммы проверяет команда `shasum -a 256 --check --ignore-missing SHA256SUMS`.

`mkimage` создаёт в каталоге `trust` центр сертификации для этой ноды и записывает на диск то, что нужно ей самой. Сохраните этот каталог: у ноды нет ни пароля, ни командной строки, и без этих ключей управлять ею невозможно.

### В виртуальной машине

Понадобятся QEMU с KVM и прошивка OVMF. В Debian и Ubuntu это пакеты `qemu-system-x86`, `qemu-utils` и `ovmf`.

```bash
qemu-img create -f qcow2 disk.qcow2 20G
cp /usr/share/OVMF/OVMF_VARS_4M.fd vars.fd
qemu-system-x86_64 -name kuberoot -machine q35,accel=kvm -cpu host -smp 2 -m 4096 \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd \
  -drive if=pflash,format=raw,unit=1,file=vars.fd \
  -drive if=virtio,format=qcow2,file=disk.qcow2 \
  -drive if=virtio,format=raw,file=kuberoot.img \
  -nic user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:50000-:50000,hostfwd=tcp:127.0.0.1:6443-:6443 \
  -serial file:console.log -display none -daemonize
```

Сейчас машина работает с загрузочного диска, а её собственный диск пуст. Укажите kubectl адрес машины и посмотрите список дисков. Первого ответа иногда приходится ждать полминуты:

```bash
sed -i "s/NODE-ADDRESS/127.0.0.1/" trust/admin.kubeconfig
kubectl --kubeconfig trust/admin.kubeconfig get disks
```

Пустой диск называется `vda`. Установите на него kuberoot:

```bash
kubectl --kubeconfig trust/admin.kubeconfig apply -f - <<'EOF'
apiVersion: node.kuberoot.dev/v1alpha1
kind: Installation
metadata:
  name: vda
spec:
  disk: vda
  reboot: true
EOF
```

Машина перезагрузится уже со своего диска. Примерно через минуту на ней будет работать кластер, и она выдаст его kubeconfig:

```bash
kubectl --kubeconfig trust/admin.kubeconfig get kubeconfigs admin -o jsonpath='{.kubeconfig}' >kuberoot.conf
kubectl --kubeconfig kuberoot.conf get nodes
```

Файл `trust/admin.kubeconfig` нужен для управления самой машиной: её дисками, обновлениями и службами. Файл `kuberoot.conf` относится к кластеру Kubernetes, который на ней работает. Чтобы остановить машину, завершите процесс: `pkill -f 'qemu-system-x86_64 -name kuberoot'`.

### На физическом компьютере

Порядок действий тот же, только вместо второго диска используется USB-накопитель. Компьютеру нужны прошивка UEFI с выключенным Secure Boot, 2 ГиБ памяти, проводная сеть с DHCP и диск, содержимое которого вам не жалко.

Узнайте имя накопителя командой `lsblk` и запишите на него образ. Всё, что было на накопителе (здесь это `/dev/sdX`), будет стёрто:

```bash
sudo dd if=kuberoot.img of=/dev/sdX bs=4M conv=fsync status=progress
```

Загрузите компьютер с накопителя. Его адрес можно узнать на сервере DHCP или прочитать на экране; подставьте этот адрес в `trust/admin.kubeconfig` вместо `NODE-ADDRESS`. Посмотрите список дисков и укажите в `Installation` имя нужного диска вместо `vda`:

```bash
kubectl --kubeconfig trust/admin.kubeconfig get disks
```

При установке этот диск будет стёрт. Когда компьютер начнёт перезагружаться, выньте накопитель. Использованные здесь ресурсы описаны в разделе [«Установка и обновление»](README.ru.md#установка-и-обновление), а о том, как добавить другие машины, рассказывает раздел [«Несколько control plane»](README.ru.md#несколько-control-plane).

## Если что-то не работает

В примерах `kuberoot-demo` — имя вашего релиза, а `tenant-example` — его пространство имён.

**Не появляется kubeconfig.** Служебный под (provisioner) пишет в журнал, чего он ждёт, по одной строке на каждое изменение в состоянии машины:

```console
$ kubectl -n tenant-example logs deployment/kuberoot-demo-provisioner
kuberoot-demo-0: not started
kuberoot-demo-0: no answer: Get "https://10.244.0.37:50000/...": connect: no route to host
kuberoot-demo-0: runs from its boot media
kuberoot-demo-0: installing onto its disk
kuberoot-demo-0: installing
kuberoot-demo-0: runs from its disk, not ready yet: readyz: etcd-readiness, ...
kuberoot-demo-0: ready
```

- Если состояние не меняется с `not started`, посмотрите на машину и её под командами `kubectl -n tenant-example get vmi,pods` и `kubectl -n tenant-example get events --sort-by=.lastTimestamp`. Сообщение `exceeded quota` означает, что квоты пространства имён не хватает для машины: освободите ресурсы или попросите администратора увеличить квоту. Сообщения `didn't have free resources (cpu, memory)` и `Insufficient devices.kubevirt.io/kvm` означают, что ни на одном хосте нет места или ни на одном нет `/dev/kvm`.
- Если состояние не меняется с `no answer`, подождите: на загруженном хосте первая загрузка занимала у нас две с половиной минуты. Через десять минут удалите экземпляр машины командой `kubectl -n tenant-example delete vmi kuberoot-demo-0`, и она запустится заново. Если ответа по-прежнему нет, хотя команда `kubectl -n tenant-example logs -l kubevirt.io=virt-launcher -c guest-console-log --tail=-1 | grep eth0` показывает адрес ноды, значит, сеть не пропускает трафик от подов к машине. [В kind](#кластер-kuberoot-на-kubevirt) это исправляет одна настройка.

**`kubectl port-forward service/kuberoot-demo` отвечает `invalid service ... Service is defined without a selector`.** Перенаправляйте порт на `deployment/kuberoot-demo-provisioner`, как показано выше: он передаёт соединения нодам.

**`kubectl port-forward` отвечает `unable to listen on any of the requested ports`.** Порт 6443 на вашем компьютере уже занят, например другим кластером. Укажите в обоих местах другой порт, скажем `26443:6443` и `https://127.0.0.1:26443`. Если не заметить этого сообщения, kubectl обратится к той, другой программе и завершится с ошибкой сертификата или по таймауту.

**С kubeconfig из ключа `admin.conf` не удаётся подключиться снаружи.** Без `external: true` или `host` в этом ключе записан внутренний адрес кластера. Обе настройки нужно задать при заказе, потому что адрес входит в сертификат.

**После перезапуска кластер пуст.** Единственная нода без `storageClass` получает новый диск с каждым новым экземпляром виртуальной машины. Как этого избежать, написано в разделе [What happens to the data](marketplace/repos/kuberoot/packages/apps/kuberoot/README.md#what-happens-to-the-data).

**`kubepkg repo add` сообщает, что индекс не подписан доверенным ключом**, или подписка не переходит в состояние готовности. Скачайте ключ ещё раз по адресу, указанному выше, и посмотрите причину:

```bash
kubectl get repositories.kubepkg.dev main -o jsonpath='{.status.conditions[*].message}'
```

**На своём компьютере kubectl отвечает `connection refused`.** Машина ещё загружается, и её последние сообщения записаны в `console.log`. Если файл пуст, прошивка не нашла загрузочный диск: проверьте путь к `kuberoot.img`. Сообщение QEMU `Could not access KVM kernel module` означает, что у вашего пользователя нет доступа к `/dev/kvm` или что виртуализация выключена в прошивке компьютера.

Если ничего не помогло, [создайте issue](https://github.com/kuberoot-dev/kuberoot/issues) и приложите журнал служебного пода или файл `console.log`.
