# Redshift OS — Hyprland Hybrid Rice

> **Ambiente Wayland híbrido moderno, fluido e esteticamente refinado, integrando a identidade visual Redshift OS com a flexibilidade do [end-4/illogical-impulse](https://github.com/end-4/dots-hyprland) e a sofisticação do [Caelestia Shell](https://github.com/caelestia-dots/shell).**

[![Arch Linux](https://img.shields.io/badge/Arch_Linux-Officially_Supported-1793D1?logo=arch-linux&logoColor=white)](https://archlinux.org)
[![Hyprland](https://img.shields.io/badge/Compositor-Hyprland-00c8ff?logo=wayland&logoColor=white)](https://hyprland.org)
[![Quickshell](https://img.shields.io/badge/Shell-Quickshell_Qt6-41CD52?logo=qt&logoColor=white)](https://quickshell.outfoxxed.me)
[![License: GPL-3.0](https://img.shields.io/badge/License-GPL--3.0-blue.svg)](./LICENSE)
[![Release: v0.1.0-beta](https://img.shields.io/badge/Release-v0.1.0--beta-green.svg)](https://github.com/Altaeir-13/RedshiftOS-dotfiles/releases/tag/v0.1.0-beta)

---

## Visão Geral

> [!NOTE]
> **Versão Oficial:** Esta é a versão **`v0.1.0-beta`** do Redshift OS (Hyprland Hybrid Rice) na branch `main`, integrando os frontends end-4 (illogical-impulse) e Caelestia Shell com testes de reprodução automatizados, instalador multiperfil para Arch Linux e identidade visual completa.

O **Redshift OS (Hyprland Hybrid Rice)** une o melhor de dois ecossistemas visuais líderes para Hyprland em um ambiente único e coeso:
- **end-4 (illogical-impulse):** Rica central de controle (`StatusCenter`), widgets funcionais, barras horizontais e verticais com controles completos, extração dinâmica de cores Material You e ampla compatibilidade.
- **Caelestia Shell:** Design escultural em Material 3, animações baseadas em física vetorial, shaders fluidos, seletor de paletas Material You e suporte avançado a papéis de parede animados.

A alternância entre as duas interfaces ocorre em **tempo de execução com um único clique ou atalho**, preservando o estado do compositor, a paleta de cores ativas e os atalhos de hardware.

**Release:** [`v0.1.0-beta`](https://github.com/Altaeir-13/RedshiftOS-dotfiles/releases/tag/v0.1.0-beta) · **Repositório:** <https://github.com/Altaeir-13/RedshiftOS-dotfiles> · **Licença:** [GPL-3.0](./LICENSE)

---

## Capturas de Tela

### 1. Interface end-4 (illogical-impulse)
![Área de Trabalho end-4](./docs/screenshots/hybrid-end4-desktop.png)
*Barra dinâmica com botão dedicado de troca de frontend, central de notificações e StatusCenter integrado.*

### 2. Interface Caelestia Shell
![Área de Trabalho Caelestia](./docs/screenshots/hybrid-caelestia-desktop.png)
*Widgets esculturais, dock flutuante, shaders de blobs e sincronização contínua com a paleta Material You.*

### 3. Alternância Reversa e Estabilidade
![Retorno para end-4](./docs/screenshots/hybrid-end4-switched-back.png)
*Transição suave e restauração instantânea do estado operacional sem perda de janelas ativas.*

---

## Características Principais

- 🌟 **Identidade Visual Redshift OS:** Símbolo da estrela em espiral flamejante distribuído como SVG vetorial e PNGs de alta definição em `~/.local/share/redshift-os/icons/`, perfeitamente integrado às barras de tarefas (superior, esquerda e direita), tela de bloqueio e terminal (Fastfetch).
- 🔄 **Rotação GPU Nativa e Contínua:** Rotação suave de 360° no símbolo nos dois frontends (end-4 e Caelestia) via `RotationAnimation` nativo do Qt6/QML (8 segundos por volta no sentido horário), linear, sem travamentos e com pausa automática ao ocultar o componente.
- 🎨 **Tingimento Dinâmico de Cores:** O símbolo do Redshift OS adapta sua cor dinamicamente conforme o papel de parede e o esquema selecionado (`m3primary` no Caelestia e `colPrimary` no end-4).
- 🎛️ **Seletor de Variantes Material You no Caelestia:** Interface nativa em `Settings > Wallpaper & style` para seleção entre Auto, Content, Expressive, Fidelity, Fruit Salad, Monochrome, Neutral, Rainbow, Tonal Spot e Vibrant com persistência bidirecional.
- 🎮 **Game Mode Integrado:** Ativação instantânea de modo jogo que salva atomicamente as configurações, desativa transições, remove cantos arredondados, gaps e bordas de janelas para latência ultrabaixa com restauração fiel do estado anterior.
- 🔄 **Dual Frontend em Tempo Real:** Alterne dinamicamente entre `end-4` e `Caelestia` via botão na barra ou pelo comando `ui-switch.sh`.
- 🛡️ **Mecanismo de Rollback da Interface:** Se o frontend secundário apresentar qualquer falha de inicialização ou crash de dependência, o sistema reverte automaticamente para a interface ativa anterior.
- 🎨 **Ponte de Cores Material You:** A paleta de 49 cores gerada pelo `matugen` a partir do seu wallpaper no end-4 é automaticamente traduzida e sincronizada para o `scheme.json` do Caelestia.
- 🎬 **Suporte a Wallpapers em Vídeo e GIF:** Integração automática com `mpvpaper` acelerado por hardware para arquivos `.mp4`, `.webm` e `.gif`.
- 🔒 **Dispatcher Inteligente de Bloqueio (`rice-lock`):** Gerencia a tela de bloqueio respeitando preferências locais (`hyprlock` nativo com o emblema Redshift OS centralizado ou lockers integrados do Quickshell).
- ⌨️ **Layout de Teclado `us` / `br`:** Alternância rápida entre teclados com atalhos de brilho e áudio unificados.
- 🛍️ **Redshift Store Nativa:** Central de aplicativos em Qt6/QML integrada nativamente ao Arch Linux (`pacman`, `yay`, AUR e AppStream), com atualização reativa aos 49 tokens Material You do sistema e guardrails de segurança avançados.
- 🖥️ **Redshift Display:** Super + P abre o painel de projeção nos dois frontends, com prévia de 15 segundos e recuperação de vídeo após desconexão. [Modos, preferências e resgate](./docs/REDSHIFT_DISPLAY.md) · [Medições e validação](./docs/REDSHIFT_DISPLAY.md#validação-de-desempenho).
- 🛡️ **Redshift Guard 2.0:** Sistema inteligente de supervisão contínua e recuperação da interface gráfica em 4 níveis (`redshift-ui-recover`), com atalhos de emergência no teclado (`Super + Ctrl + Shift + B` e `Ctrl + Super + R`), entrada de menu no launcher, serviço watchdog no systemd de usuário, recuperação de wallpaper/temas sem reiniciar aplicações e guia de resgate via TTY.
- 📦 **Perfis Declarativos de Instalação:** Instale exatamente o que precisa através dos perfis `minimal`, `hybrid` ou `complete` (todos integrando a Redshift Store e o UI Recovery).

---

## Requisitos do Sistema

- **Arquitetura:** `x86_64`.
- **GPU:** Suporte a OpenGL / Vulkan (Intel, AMD ou NVIDIA com modesetting habilitado).
- **Memória RAM:** Mínimo de 4 GiB (recomendado 8 GiB ou mais para compilação rápida do QuickShell).
- **Armazenamento Livre:** Mínimo de 15 GiB de espaço livre no disco raiz (`/`).
- **Acesso à Internet:** Necessário durante a instalação para download e compilação de pacotes.

---

## Distribuições Suportadas

| Sistema | Status | Observação |
| :--- | :--- | :--- |
| **Arch Linux** (`x86_64`) | ✅ Oficialmente suportado | Validado em CI (testes sandbox) e em VM Arch Linux. |
| Derivadas do Arch (EndeavourOS, CachyOS, Manjaro, Garuda…) | ⚠️ Usam o caminho do Arch, **não testadas** por este projeto | Detectadas pelo instalador como `arch` (por `ID` ou `ID_LIKE=arch`; neste último caso com o aviso upstream de correspondência por semelhança). |
| Fedora, Gentoo, Nix (`--via-nix`), Debian/Ubuntu/openSUSE e outras | ❌ Sem suporte oficial | Código herdado do upstream mantido; **exige confirmação explícita** (ver abaixo). |

- **Arch Linux:** **Oficialmente suportado e homologado.** O instalador resolve automaticamente metapacotes PKGBUILD, dependências oficiais e pacotes do AUR via `yay-bin`.
- **Outras Distribuições (sem suporte oficial):** o código herdado do upstream `end-4/dots-hyprland` para **Fedora** (`sdata/dist-fedora`), **Gentoo** (`sdata/dist-gentoo`) e **Nix / `--via-nix`** (`sdata/dist-nix`, também usado como fallback para Debian, openSUSE e distribuições não reconhecidas) **continua presente no repositório e não foi removido**, em respeito ao projeto original. Porém, **essas implementações não possuem suporte oficial no Hybrid Rice e não foram validadas com a integração Caelestia** (plugin `Caelestia`, `libcava`, `qt6-m3shapes`, `ui-switch.sh`, pontes de cores). Elas só instalam as dependências do end-4; o frontend Caelestia pode ficar incompleto ou não funcionar.
  - **O que o instalador faz fora do Arch:** exibe um aviso vermelho de distribuição não suportada **antes de qualquer alteração no sistema, antes da criação de arquivos de log e antes de qualquer chamada ao gerenciador de pacotes**.
  - **Subcomandos que modificam o sistema ou o ambiente do usuário:** `./setup install`, `./setup install-deps`, `./setup install-setups`, `./setup install-files` (que executa sincronizações com `rsync --delete` em pastas gerenciadas), `./setup exp-update`, `./setup exp-merge` e `./setup uninstall` exigem confirmação interativa explícita (`[y/N]`, padrão **Não**).
  - Em modo não interativo (`-f` / `--force`), o instalador **aborta imediatamente sem efeitos colaterais** (zero arquivos criados ou modificados, inclusive logs), a menos que a autorização explícita seja fornecida via variável de ambiente: `HYBRID_ALLOW_UNSUPPORTED_DISTRO=true`.
  - Simulações com `--dry-run` e subcomandos puramente informativos (como `help`, `checkdeps`) exibem o aviso sem abortar.
  - Para prosseguir por sua conta e risco (não recomendado): `HYBRID_ALLOW_UNSUPPORTED_DISTRO=true ./setup install --profile minimal -f`.

---

## Perfis de Instalação

| Perfil | Descrição | Espaço em Disco |
| :--- | :--- | :--- |
| **`minimal`** | Hyprland + end-4 core essencial. Ideal para hardware modesto ou usuários focados em desempenho absoluto. | ~3.8 GiB |
| **`hybrid`** *(Padrão)* | end-4 + Caelestia Hybrid + Plugin C++ nativo + pontes de cores e wallpapers animados. | ~7.5 GiB |
| **`complete`** | Híbrido completo + suite expandida de ferramentas de terminal e mídia (`fish`, `kitty`, `foot`, `starship`, `easyeffects`). | ~7.6 GiB |

---

## Procedimento de Instalação

### 1. Clonar o Repositório
Clone o repositório com todos os submódulos necessários a partir da branch principal (`main`):

```bash
git clone --recursive https://github.com/Altaeir-13/RedshiftOS-dotfiles.git ~/RedshiftOS-dotfiles
cd ~/RedshiftOS-dotfiles
```

Para instalar exatamente a versão publicada (recomendado para reproduzibilidade), use a tag da release:
```bash
git clone --recursive --branch v0.1.0-beta https://github.com/Altaeir-13/RedshiftOS-dotfiles.git ~/RedshiftOS-dotfiles
cd ~/RedshiftOS-dotfiles
```
> O `git` precisa estar instalado antes do clone (`sudo pacman -S --needed git`). O instalador instala os demais pré-requisitos (como `rsync`) no Arch Linux.

### 2. Simulação Não-Destrutiva (Recomendado)
Antes de efetuar alterações, você pode testar a instalação sem modificar arquivos:
```bash
./setup install --profile hybrid --dry-run
```

### 3. Instalar o Rice
Para instalar com o perfil híbrido padrão:
```bash
./setup install --profile hybrid
```

Para instalação automatizada/não-interativa:
```bash
./setup install --profile hybrid -f --log-file ~/install-hybrid.log
```

Para o perfil completo com todos os terminais e ferramentas extras:
```bash
./setup install --profile complete -f
```

O **Redshift Display** é instalado automaticamente nos três perfis. Em uma instalação existente, `./setup install-files --profile <perfil>` atualiza o painel e o backend. Requer Hyprland 0.57.2 ou posterior com configuração Lua. [Instalação e diagnóstico do Redshift Display](./docs/REDSHIFT_DISPLAY.md#instalação).

---

## Dependências do AUR e Considerações de Segurança

O perfil híbrido compila e instala dependências oficiais e componentes do Arch User Repository (AUR), incluindo:
- `qt6-m3shapes-git`: Primitivas vetoriais de animação do Caelestia.
- `libcava`: Biblioteca de visualização de espectro de áudio.
- `ttf-material-symbols-variable-git`, `ttf-rubik-vf`: Tipografia da interface.
- `breeze-plus`, `darkly-bin`: Estilos de janelas e temas Qt.

### Modos de Instalação e Confirmação de Pacotes:
- **Modo Interativo Padrão (`./setup install`):**
  O instalador opera com confirmação ativada (`$ask=true`). O `yay` e o `pacman` solicitam confirmação ao usuário, permitindo revisar a lista de dependências, inspecionar diffs e verificar PKGBUILDs de terceiros antes de autorizar a compilação e a instalação no sistema.
- **Modo Automatizado (`./setup install -f` ou `--force`):**
  Indicado exclusivamente para testes, integração contínua (CI) e instalações não-assistidas em ambientes descartáveis ou VMs limpas. Neste modo, `--noconfirm` é propagado para `pacman` e `yay` aceitando seleções automáticas.

> [!WARNING]
> O uso de `-f` / `--force` suprime confirmações de instalação, mas **nunca remove pacotes do usuário nem autoriza a exclusão silenciosa** de dados pessoais ou diretórios desconhecidos. A remoção de pacotes legados/obsoletos só ocorre sob autorização explícita com a variável `ALLOW_REMOVE_DEPRECATED=true` (ou via confirmação `[y/N]` no modo interativo).

### Proteção de Submódulos e Arquivos Pessoais
Caso o caminho de um submódulo Git (como `shapes`) já contenha arquivos preexistentes do usuário ou alterações não gerenciadas:
- O instalador **aborta imediatamente**, sem sobrescrever ou apagar qualquer arquivo.
- Se desejar que o instalador arquive automaticamente o diretório conflitante com um identificador único fora do repositório (`~/.local/state/dots-hyprland/submodule-backups/`), execute com a opção explícita:
  ```bash
  ./setup install --archive-submodule-conflicts
  ```

---

## Operação do Ambiente Híbrido

### Alternando entre Interfaces
1. **Via Barra Gráfica:** Clique no ícone de alternância localizado na barra superior do desktop.
2. **Via Terminal ou Atalho (`Super + Tab`):**
   ```bash
   # Execução direta pelo comando no PATH (~/.local/bin/ui-switch.sh):
   ui-switch.sh caelestia   # Ativar Caelestia Shell
   ui-switch.sh end4        # Ativar end-4 (illogical-impulse)

   # Ou pelo caminho de instalação do Quickshell:
   ~/.config/quickshell/ui-switch.sh caelestia
   ```

### Bloqueio de Tela
Acione a tela de bloqueio com `SUPER + L` ou via terminal:
```bash
rice-lock
```
O dispatcher detecta qual interface está em execução e aciona a rotina correta.

### Diagnóstico e Resiliência (Redshift Doctor)
Para diagnosticar a saúde dos componentes, plugins nativos e compatibilidade após atualizações do Arch Linux:
```bash
redshift-doctor --check           # Diagnóstico completo somente-leitura
redshift-doctor --check caelestia  # Diagnóstico focado no Caelestia
redshift-doctor --check guard      # ABI e monitoramento de atualizações
redshift-doctor --check display    # Projeção, IPC, persistência e recuperação
redshift-doctor --repair guard     # Recompilação assistida dos pacotes do Redshift
```
Consulte [`docs/REDSHIFT_DOCTOR.md`](./docs/REDSHIFT_DOCTOR.md) para detalhes completos da arquitetura de resiliência.

### Atualizando as Configurações
Para atualizar o rice preservando customizações locais:
```bash
cd ~/RedshiftOS-dotfiles
git pull
./setup install-files
```

---

## Redshift Store — Central de Aplicativos

O Redshift OS inclui a **Redshift Store**, uma central moderna de software desenvolvida em **Qt6/QML e PyQt6**, inspirada na usabilidade da Microsoft Store e profundamente integrada ao ecossistema Arch Linux:

- **Busca Unificada e Enriquecida:** Pesquise aplicativos oficiais via `pacman`, descubra pacotes do AUR via API RPC v5 e visualize descrições detalhadas, ícones e metadados providos pelo AppStream.
- **Sincronização Dinâmica com Material You:** Adapta automaticamente suas cores aos 49 tokens do tema do sistema (gerado pelo `matugen` no end-4 ou Caelestia) via inotify (`QFileSystemWatcher`).
- **Segurança de Nível de Sistema Operacional:** Bloqueia a remoção de pacotes essenciais do sistema (`pacman`, `linux`, `glibc`, `systemd`, `hyprland`, `quickshell`), valida entradas contra injeção de parâmetros, impede a compilação do AUR sob root (`EUID != 0`) e delega privilégios ao Polkit (`pkexec`).
- **Acesso Rápido:**
  ```bash
  redshift-store                  # Abrir a loja
  redshift-store --page updates   # Abrir diretamente na aba de atualizações
  redshift-store --page installed # Abrir na lista de pacotes instalados
  ```
- **Documentação Detalhada:**
  - Guia Completo do Usuário: [docs/REDSHIFT_STORE.md](./docs/REDSHIFT_STORE.md)
  - Arquitetura de Software e Modelos: [docs/REDSHIFT_STORE_ARCHITECTURE.md](./docs/REDSHIFT_STORE_ARCHITECTURE.md)

---

## Redshift Guard 2.0 — Supervisão e Recuperação da Interface

O instalador oficial configura e valida o Guard nos perfis `minimal`, `hybrid` e `complete`. No login, o Hyprland inicia o serviço de usuário `redshift-ui-watchdog.service`, que supervisiona os frontends Quickshell. O Guard testa a resposta do IPC, recupera o frontend da sessão e mantém os aplicativos abertos.

### Arquitetura de Recuperação em 4 Níveis

1. **Nível 1 (Diagnóstico Não-Destrutivo e Respeito a Locks):**
   - Valida a presença da sessão gráfica Hyprland. Se inativa (ex: sessão encerrada ou terminal puro), fornece orientação segura para TTY e encerra.
   - Detecta bloqueio de tela (`hyprlock`) e suspende ações destrutivas para preservar a tela de bloqueio e senhas digitadas.
   - Respeita transições ativas (`switch.lock`) acionadas pelo `ui-switch.sh`, evitando condições de corrida.
   - Se o frontend ativo e o socket IPC estiverem saudáveis, nenhuma ação desnecessária é tomada (idempotência estrita).
2. **Nível 2 (Recuperação de Wallpaper e Preservação de Cores):**
   - Se apenas o papel de parede ou player de vídeo (`mpvpaper`/`video-bridge`) falhar ou for corrompido, executa a recuperação seletiva sem reiniciar a barra de tarefas e preservando integralmente os 49 tokens Material You e arquivos de tema (`colors.json`, `applied_scheme_type.txt`).
3. **Nível 3 (Reinício Controlado do Frontend Ativo):**
   - Se o frontend estiver ausente ou congelado (timeout de IPC de 2 s), realiza o encerramento gracioso (`SIGTERM`), limpeza limitada aos PIDs do frontend e ao display atual e inicialização em nova sessão (`setsid`), validando a resposta do socket antes de liberar.
4. **Nível 4 (Fallback e limite de tentativas):**
   - Após três falhas observadas em 60 segundos, tenta o frontend alternativo via `ui-switch.sh` quando disponível no perfil e dentro do limite de falhas.
   - O watchdog limita os reinícios automáticos em uma janela de cinco minutos. Quando o fallback também falha ou está indisponível, o supervisor pausa a recuperação até um reinício explícito ou uma alternância concluída via UI Switch.

O Guard verifica alterações de pacotes após transações do Pacman e consulta atualizações oficiais com `checkupdates`. O Doctor apresenta incompatibilidades do Quickshell com Qt e dependências dinâmicas quebradas do Caelestia e da libcava, incluindo sndio quando usado. [Arquitetura, comandos e logs](./docs/REDSHIFT_DOCTOR.md).

### Atalhos de Teclado no Hyprland

| Atalho | Ação Executada | Descrição |
| :--- | :--- | :--- |
| `SUPER + P` | `redshift-display --cycle` | Abre a projeção ou avança para o próximo modo disponível. |
| `SUPER + CTRL + SHIFT + P` | `redshift-display --safe` | Recupera uma saída de vídeo funcional. |
| `SUPER + ALT + P` | `hl.dsp.window.pin()` | Fixa ou desafixa a janela atual. |
| `SUPER + CTRL + SHIFT + B` | `redshift-ui-recover --soft` | **Recuperação de Emergência da Interface:** Restaura a barra de tarefas e papéis de parede sem fechar suas janelas e aplicações. |
| `CTRL + SUPER + R` | `redshift-ui-recover --restart` | **Reinício Controlado do Frontend:** Força o reinício controlado da interface ativa com validação pós-startup. |
| `SUPER + J` | IPC `quickshell:barToggle` | **Ocultar/Exibir Barra:** Alterna a visibilidade da barra de tarefas de forma limpa (não computado como falha). |

### Menu de Aplicativos e Launcher

O sistema disponibiliza a entrada de menu desktop **"Reiniciar Interface do Redshift OS"** (`redshift-ui-recover.desktop`):
- Localizável no inicializador (`Fuzzel` / menu de aplicativos) sob a categoria **Sistema / Utilitários**.
- Executa a recuperação não-destrutiva (`--soft`).
- Oferece ações de clique direito:
  - *Reiniciar Interface (Frontend Ativo)* (`--restart`).
  - *Recuperação Completa (Hard Recovery)* (`--hard`).

### Comandos de Linha de Comando (CLI)

```bash
# Exibir status detalhado de saúde de todos os componentes gráficos
redshift-ui-recover --status

# Verificação silenciosa de integridade (Exit: 0=OK, 1=Crítico, 2=Degradado/Aviso)
redshift-ui-recover --check

# Executar recuperação conservadora em 4 níveis (atalho SUPER + CTRL + SHIFT + B)
redshift-ui-recover --soft

# Reiniciar ordenadamente o frontend gráfico ativo
redshift-ui-recover --restart

# Recuperação completa forçada (frontend ativo + wallpaper + hyprctl reload)
redshift-ui-recover --hard

# Exibir as últimas linhas do histórico de diagnóstico e recuperação
redshift-ui-recover --logs 50

# Executar o supervisor contínuo (daemon watchdog)
redshift-ui-recover --watchdog
```

### Serviço Watchdog do Systemd

O serviço de usuário do systemd supervisiona ativamente a interface em segundo plano:
- Arquivo de unidade: `~/.config/systemd/user/redshift-ui-watchdog.service`.
- Inicia automaticamente na inicialização da sessão gráfica (`graphical-session.target`) configurado em `execs.lua`.
- Opera a cada 5 segundos avaliando o IPC do Quickshell, respeitando bloqueios de tela (`hyprlock`), locks de transição (`switch.lock`) e aplicando cooldown de segurança caso atinja mais de 3 recuperações em 5 minutos.
- Comandos de controle:
  ```bash
  systemctl --user status redshift-ui-watchdog.service  # Verificar status
  systemctl --user restart redshift-ui-watchdog.service # Reiniciar serviço
  systemctl --user stop redshift-ui-watchdog.service    # Parar temporariamente
  ```

---

## Backups e Recuperação Manual

### Backups Automáticos
- **Backup de Conflitos Globais:** Antes de sobrescrever qualquer arquivo ou diretório conflitante, o instalador gera automaticamente um snapshot completo em:
  ```
  ~/ii-original-dots-backup/
  ```
  *(Em reexecuções sucessivas ou se a pasta já existir, são criados diretórios timestampados com formato `~/ii-original-dots-backup-AAAAMMDD-HHMMSS/`).*
- **Proteção em Sincronizações com `rsync --delete`:** Diretórios gerenciados (`quickshell/ii`, `quickshell/caelestia-hybrid` e `hypr/hyprland`) utilizam sincronização com deleção para manter paridade exata com o repositório. Arquivos não gerenciados ou adicionados manualmente pelo usuário dentro dessas pastas são **automaticamente movidos para o diretório de backup** (`~/ii-original-dots-backup-*/sync-deleted/<componente>/`) antes da sincronização, nunca sendo excluídos silenciosamente.
- **Customizações Permanentes:** Para configurações próprias que **nunca** devem ser modificadas ou sincronizadas pelo instalador, utilize a pasta dedicada:
  ```
  ~/.config/hypr/custom/
  ```
  *(Arquivos como `monitors.lua`, `workspaces.lua` e `general.lua` são sincronizados com `--ignore-existing` e permanecem 100% sob controle do usuário).*

### Guia de Resgate e Recuperação via TTY
Caso uma transição trave, o compositor fique sem resposta ou ocorra alguma degradação gráfica:
1. Abra um terminal virtual via `Ctrl + Alt + F3` (ou `F4`, `F5`) ou conecte-se via SSH.
2. Faça login com seu usuário.
3. Utilize o utilitário oficial de recuperação do Redshift OS:
   ```bash
   # Diagnosticar estado atual dos componentes
   redshift-ui-recover --status

   # Executar recuperação conservadora automatizada
   redshift-ui-recover --soft

   # Se necessário forçar reinício do frontend ativo
   redshift-ui-recover --restart

   # Forçar retorno seguro à interface end-4
   ui-switch.sh end4

   # Diagnóstico completo de componentes e pacotes
   redshift-doctor --check ui
   ```
4. Retorne à sessão gráfica do Hyprland via `Ctrl + Alt + F1` (ou `F2`).
5. Para restaurar um arquivo específico do backup gerado pelo instalador:
   ```bash
   cp -r ~/ii-original-dots-backup/.config/<arquivo-desejado> ~/.config/
   ```
6. Para consultar o log da última instalação e verificar passos executados:
   ```bash
   cat ~/.local/state/illogical-impulse/logs/setup-*.log | tail -n 50
   ```

---

## Limitações Conhecidas

> [!IMPORTANT]
> - **Escopo do Rollback:** O mecanismo de rollback automático embutido em `ui-switch.sh` aplica-se **estritamente à alternância em tempo real da interface visual (frontends)**. Ele **não constitui um rollback transacional do sistema operacional nem do gerenciador de pacotes pacman**.
> - **Ambientes Virtualizados (VMs):** O daemon `ydotool` requer acesso a `/dev/uinput`. Em algumas VMs, pode ser necessário carregar o módulo manualmente: `sudo modprobe uinput`.
> - **Placas NVIDIA:** Recomenda-se adicionar o parâmetro de kernel `nvidia-drm.modeset=1` e desabilitar cursores de hardware (`export WLR_NO_HARDWARE_CURSORS=1`) no Hyprland caso observe travamentos visuais.
> - **Recursos Pessoais:** Arquivos pessoais (como wallpapers locais em `~/Pictures`, chaves SSH ou tokens de API) **não são distribuídos** no repositório por razões de privacidade e licença.

---

## Desenvolvimento e CI

- **Testes locais (sandbox, sem tocar no sistema):** `bash tests/run-tests.sh`.
- **CI (`.github/workflows/ci.yml`):** executa `Static Syntax & Portability Checks` e `Automated Regression Test Suite (Sandboxed)` em cada Pull Request para `main` e push para `main` ou branches `feature/**`.
- **Workflows herdados do upstream** (moderação automática, notificações do end-4) foram **desativados** e estão preservados em [`.github/workflows-disabled/`](./.github/workflows-disabled/README.md), com a justificativa de cada decisão.
- O README original do upstream foi preservado em [`docs/upstream/END4-README.md`](./docs/upstream/END4-README.md).

---

## Atribuições e Licenciamento

Este projeto respeita e preserva integralmente os direitos dos autores originais:

- **Base do Sistema e Frontend `ii` / `waffle`:**
  Desenvolvido por **[end-4](https://github.com/end-4)** sob a licença **GNU GPLv3**.
  Consulte [`LICENSE`](./LICENSE) para o texto completo da licença.
- **Frontend Caelestia Hybrid e Plugin C++:**
  Desenvolvido pela equipe **[Caelestia Dots](https://github.com/caelestia-dots/shell)** sob a licença **GNU GPLv3**.
  Código do plugin compilado e integrado a partir da revisão upstream fixada `454f46da`.
- **Camada de Integração Híbrida (`ui-switch.sh`, `rice-lock`, bridges de cores e vídeo):**
  Licenciada sob a licença **GNU GPLv3**.
- **Tipografia e Fontes:**
  - *Google Sans Flex*: Open Font License (OFL).
  - *JetBrains Mono Nerd Font*: SIL OFL / Apache-2.0.
  - *Material Symbols Variable*: Apache-2.0.
  - *Readex Pro / Rubik VF*: SIL OFL.
- **Ícones e Temas:**
  - *Fluent System Icons*: Microsoft (Licença MIT).
  - *Adwaita GTK Theme*: GNU LGPL-2.1.
  - *Bibata Modern Classic*: GNU GPLv3.
