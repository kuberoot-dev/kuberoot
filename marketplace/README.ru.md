# Каталог kuberoot для Cozystack

В этом каталоге лежит репозиторий пакетов для маркетплейса [Cozystack](https://cozystack.io). Когда администратор его подключит, тенанты увидят в разделе **Kubernetes Distributions** пять приложений:

| Приложение | Kind | Что устанавливает |
|---|---|---|
| [kuberoot](repos/kuberoot/packages/apps/kuberoot/README.md) | `Kuberoot` | Кластер на одном из дистрибутивов, на виртуальных машинах тенанта |
| [kubepkg](repos/kuberoot/packages/apps/kubepkg/README.md) | `Kubepkg` | Менеджер пакетов в кластере Kubernetes, который у тенанта уже есть |
| [kuberoot-handbook](repos/kuberoot/packages/apps/kuberoot-handbook/README.md) | `KuberootHandbook` | Документация |
| [kuberoot-lab](repos/kuberoot/packages/apps/kuberoot-lab/README.md) | `KuberootLab` | Пять упражнений в браузере |
| [kuberoot-workbench](repos/kuberoot/packages/apps/kuberoot-workbench/README.md) | `KuberootWorkbench` | Кластер, документация и упражнения одним заказом |

Как подключить каталог и заказывать из него приложения, рассказывает [инструкция по установке](../INSTALL.ru.md).

Артефакт и образы подписывают процессы GitHub Actions этого репозитория, поэтому хранить ключ подписи никому не нужно:

```bash
cosign verify ghcr.io/kuberoot-dev/kuberoot/catalog:v0.1.1 \
  --certificate-identity https://github.com/kuberoot-dev/kuberoot/.github/workflows/publish.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

## Как запускается кластер

У kuberoot нет установщика, который запускают по SSH. Обычно его ставят вручную: записывают носитель со своими ключами, загружают с него машину и отправляют ноде объект `Installation`. Здесь то же самое делает `kuberoot-provisioner` — небольшой под, который создаётся для каждого заказа.

1. Он создаёт ключи, которым доверяют машины, и записывает для каждой из них диск с настройками. Это объект Secret, который KubeVirt подключает к машине как образ ISO с меткой `KUBEROOT-SEED`; машины не запускаются, пока его нет. Ни в чарте, ни в релизе Helm, ни в загрузочном образе ключей нет.
2. Машина загружается с загрузочного носителя — containerDisk, одинакового для всех. Программа kinit находит диск с настройками и открывает API ноды с ключами, которые на нём лежат.
3. provisioner отправляет объект `Installation` для пустого диска, и машина перезагружается уже с него.
4. Первая готовая машина создаёт кластер. Остальные по одной присоединяются к ней с помощью объектов `JoinTicket` и `Membership` и становятся участниками её etcd.
5. provisioner копирует kubeconfig администратора с ноды в объект Secret `<релиз>-admin-kubeconfig` и направляет Service на готовые машины. Селектора у этого Service нет: машина с новым диском тоже отвечает по API, но до присоединения это API её собственного пустого кластера.

После этого provisioner продолжает следить за машинами. Если машина вернулась с пустым диском, она снова проходит шаги начиная с третьего, а `JoinTicket` удаляет из хранилища её предшественницу. Все решения принимает одна функция без побочных эффектов, `Plan` в [pkg/provision](../pkg/provision/plan.go). Её же запускает первое упражнение.

Сетевой интерфейс машины соединён мостом с её подом, поэтому адрес ноды совпадает с адресом пода и ноды связываются друг с другом без туннеля. Когда KubeVirt создаёт новый экземпляр машины, этот адрес меняется.

## Как загрузить другой образ

Дистрибутиву, построенному на kuberoot, не нужен собственный чарт, чтобы работать здесь. Его образ должен быть containerDisk с носителем, который создала программа `mkimage` из kuberoot 0.3.0 или новее: более ранние релизы не читают диск с настройками.

1. Соберите дистрибутив. В результате получится каталог с файлами `vmlinuz.efi`, `initrd.cpio`, `rootfs.squashfs`, `systemd-boot.efi` и `VERSION`.
2. Сделайте из него containerDisk скриптом из этого репозитория. Скрипт не записывает на диск ни ключей, ни настроек, поэтому образ можно публиковать.

   ```bash
   marketplace/tools/node-disk.sh out/amd64 amd64 ghcr.io/example/mydistro/node:v1.0.0
   docker push ghcr.io/example/mydistro/node:v1.0.0
   ```

3. Закажите `Kuberoot` и укажите этот образ в `image`. Настройка `distribution` тогда определяет только допустимые размеры, число нод и порты; выберите тот дистрибутив, от которого происходит ваш профиль. В `args` передаются аргументы ядра вашего дистрибутива.

Собственный каталог может предлагать такой дистрибутив под его именем. Для этого приложение создаёт HelmRelease, который берёт чарт из этого каталога (`chartRef` на ExternalArtifact `kuberoot-apps-default-kuberoot` в `cozy-system`) и задаёт `image`; так устроен [workbench](repos/kuberoot/packages/apps/kuberoot-workbench/templates/_helpers.tpl). Администратору придётся подключить и этот каталог. Чтобы ни от чего не зависеть, скопируйте чарт и добавьте свой образ в `files/distributions.yaml`: всё, что чарт и provisioner знают о дистрибутивах, записано в этом файле.

provisioner рассчитывает, что нода открывает API ноды на порту 50000 с ресурсами `osconfigs`, `disks`, `installations`, `kubeconfigs`, `jointickets` и `memberships`, а API Kubernetes — на порту 6443. Для трёх нод control plane должен работать на etcd.

## Почему сделано так

**Виртуальные машины**, потому что дистрибутив — это ядро, init и нода. Приложение Kubernetes из состава Cozystack запускает control plane в подах, и от kuberoot при таком подходе ничего бы не осталось.

**Собственный образ проекта**, потому что он устанавливается за минуту и это тот же образ, который вы запустите на физическом компьютере. Другого дистрибутива под ним нет.

**Контроллер вместо Job**, потому что от трёх нод без постоянных томов есть польза, только если потерянную ноду кто-то возвращает в кластер.

**kubepkg ставится в кластер Cozystack**, потому что во всех дистрибутивах kuberoot, где работают поды, он уже есть. Его чарт — копия опубликованного, и `make vendor` их сравнивает.

## Что заказать нельзя

- `rt` гарантирует, что программа укладывается в сроки, измеряемые микросекундами. Для этого нужны процессоры, выделенные машине, хост, ядро которого их не прерывает, и неэмулируемые часы. У виртуальной машины на общем хосте ничего этого нет.
- `slim` существует только для riscv64 и работает там в эмуляторе учебного сайта.

## Документация и упражнения

Код в `site/` собирает из файлов Markdown этого репозитория сайт с документацией и завершается с ошибкой, если ссылка никуда не ведёт. Код в `labs/` компилирует kuberoot и kubepkg в WebAssembly. Приложения, которые раздают документацию и упражнения, используют один образ `ghcr.io/kuberoot-dev/kuberoot/site`, и те же файлы опубликованы на GitHub Pages.

В четырёх пакетах kuberoot есть ещё серверы и клиенты, которые не могут работать в браузере. При сборке `labs/build.sh` исключает эти файлы, а остальные не меняет. Модуль занимает 29 МБ, в сжатом виде — 6 МБ.

## Как вносить изменения

```bash
make -C marketplace check       # charts, entries, references; every check is also tried on a broken copy
make -C marketplace vendor      # the copy of kubepkg's chart is the published one
make -C marketplace validate    # Cozystack's validator; tools/cozypkg.sh downloads it
make -C marketplace gen         # the catalog entries, after a change of a schema, an icon or appdefs.yaml
make -C marketplace lab-test    # builds the site and solves every lab in a browser, needs Docker
```

Скрипт `tools/sandbox-e2e.sh` устанавливает приложения с помощью Helm в одно пространство имён любого кластера с KubeVirt и пользуется тем, что получилось: пропускает трафик через router, перегревает пресс в iot, задаёт вопрос модели в ai и стирает одну из трёх нод.

## Как опубликовать версию

У каталога собственные версии. В его чартах указан релиз kuberoot, с образов которого загружаются машины.

1. Выпустите релиз kuberoot с тегом `vX.Y.Z` и выполните `gh workflow run images.yml --ref main -f tag=vX.Y.Z`: эта команда соберёт загрузочные образы всех дистрибутивов из `files/distributions.yaml` и образ provisioner. Укажите эту версию в `files/distributions.yaml`, в `provisionerImage` и в `appVersion` чарта.
2. Укажите версию каталога в `index/kuberoot.yaml`, в `image` документации и упражнений и в `INSTALL.md`, затем выполните `make gen check`.
3. После слияния отправьте тег `catalog-vX.Y.Z`.
4. Выполните `gh workflow run publish.yml --ref main -f version=vX.Y.Z`. Запускать нужно из `main`: ветка входит в идентификатор, которым подписан каталог, а в индексе указан один идентификатор для всех версий.

Новые пакеты на ghcr.io закрыты, пока их не сделают публичными в настройках.
