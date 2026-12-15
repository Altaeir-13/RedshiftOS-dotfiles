# Redshift Display

Use **Super + P** para abrir a projeção na tela com foco. Pressione novamente para avançar entre as opções disponíveis. As setas também mudam a seleção. Enter ou clique aplica uma prévia. Esc fecha o painel e, durante a confirmação, reverte a prévia. O modo atual aparece marcado. Com uma única saída disponível, o painel mantém as quatro opções visíveis e desabilita as três incompatíveis.

| Modo | Identificador | Resultado |
| --- | --- | --- |
| Tela do computador somente | `internal` | Usa a tela integrada ou a saída principal identificada. |
| Duplicar | `mirror` | Espelha a principal nos destinos selecionados usando o Hyprland. |
| Estender | `extend` | Cria áreas independentes em todas as saídas elegíveis. |
| Segunda tela somente | `external` | Verifica os destinos externos antes de desligar a principal. |

No end-4, o atalho cancela a busca que seria aberta ao soltar Super, deixando o teclado disponível para o painel de projeção. Um toque em Super continua abrindo a busca. Com o Quickshell indisponível, o Fuzzel comum abre ao soltar Super isoladamente. Super + P abre o seletor de projeção.

**Super + Ctrl + Shift + P** recupera uma saída, inclusive com o Quickshell indisponível. **Super + Alt + P** fixa a janela atual. **Super + Shift + P** controla a reprodução de mídia e **Super + Ctrl + P** alterna as famílias de painéis no end-4.

## Instalação

O instalador copia o executável para `${XDG_BIN_HOME:-$HOME/.local/bin}` nos perfis `minimal`, `hybrid` e `complete`. O perfil `minimal` integra o painel ao end-4. Os outros dois habilitam também o Caelestia Hybrid. São necessários Hyprland **0.57.2 ou superior em modo Lua** e Python 3 da distribuição. O painel usa o Quickshell já instalado. O Fuzzel do perfil serve como alternativa se o IPC do frontend estiver indisponível.

```bash
./setup install --profile hybrid
./setup install-files --profile hybrid
./setup install-files --profile hybrid --dry-run
```

Em uma instalação existente, use o perfil ativo. O instalador registra o código e os arquivos QML no manifesto usado pela desinstalação. As preferências e o histórico vivem fora dos diretórios gerenciados do painel. O backup do instalador acompanha arquivos anteriores de configuração. Saídas configuradas em `monitors.lua`, `workspaces.lua` e `custom/` pertencem ao usuário.

## Preferências

O arquivo opcional `${XDG_CONFIG_HOME:-$HOME/.config}/redshift/display/preferences.json` usa o esquema abaixo. Veja os conectores com `redshift-display --list`.

```json
{
  "schema": 1,
  "primary": "eDP-2",
  "external": ["HDMI-A-2", "DP-3"],
  "allow_virtual": []
}
```

- `primary` escolhe o conector explicitamente quando conectado. Sem a preferência, a seleção considera eDP, LVDS e DSI. Num desktop, usa a principal já confirmada quando conectada e, em seguida, prefere uma saída independente na origem do layout com desempate pelo nome.
- `external` define os destinos de **Duplicar** e **Segunda tela somente**. Omitir o campo ou usar uma lista vazia seleciona todas as demais saídas elegíveis. **Estender** inclui toda saída elegível.
- `allow_virtual` permite conectores virtuais específicos. Por padrão, o inventário pode listá-los, enquanto a projeção usa as saídas físicas identificadas pelo backend DRM. Uma tela conectada e desativada pode ser ativada pelo painel.

A extensão reaproveita posições explícitas válidas, a geometria independente em uso e as posições lembradas. Saídas novas ou com coordenadas sobrepostas são acomodadas à direita, usando tamanho lógico, escala e transformação. A seleção conserva resoluções e taxas de atualização que o compositor consegue aplicar.

## Terminal e recuperação

```bash
redshift-display
redshift-display --toggle
redshift-display --cycle
redshift-display --list
redshift-display --status
redshift-display --json
redshift-display --mode mirror
redshift-display --confirm
redshift-display --restore
redshift-display --safe
redshift-doctor --check display
redshift-doctor --check display --json
```

`--mode` abre uma prévia de 15 segundos, inclusive quando acionado pelo terminal. Use `--confirm` dentro dessa janela para gravar a configuração. O prazo inclui o tempo em suspensão. `--restore` reverte uma prévia ou, fora dela, reaplica a última projeção confirmada da sessão quando compatível com os conectores presentes. `--safe` garante uma saída independente disponível e suspende a reaplicação automática na sessão atual. Uma nova confirmação ou uma restauração explícita encerra essa suspensão. Ao desconectar o último destino de **Segunda tela somente**, o backend recupera uma saída e evita trocar para a tela externa automaticamente na mesma sessão.

| Saída | Significado |
| --- | --- |
| 0 | Comando concluído |
| 2 | Argumento inválido |
| 3 | Dependência, versão, diagnóstico ou comunicação IPC |
| 4 | Modo ou configuração indisponível |
| 5 | Operação concorrente ou confirmação pendente |
| 6 | Mudança de topologia, falha de validação ou de recuperação |
| 7 | Problema nas preferências, no estado ou diretório XDG |
| 130 | Operação interrompida |

### Resgate pelo TTY

1. Acesse um TTY com **Ctrl + Alt + F3**. Entre com o mesmo usuário que iniciou o Hyprland.
2. Liste as instâncias e confira o PID e o socket Wayland. Copie a assinatura da sessão afetada. Se houver mais de uma, use o campo `wl_socket` e o PID para escolher.

   ```bash
   export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
   hyprctl -j instances
   ```

3. Substitua `ASSINATURA` e execute a recuperação pelo socket do compositor.

   ```bash
   "${XDG_BIN_HOME:-$HOME/.local/bin}/redshift-display" --instance 'ASSINATURA' --diagnose
   "${XDG_BIN_HOME:-$HOME/.local/bin}/redshift-display" --instance 'ASSINATURA' --safe
   "${XDG_BIN_HOME:-$HOME/.local/bin}/redshift-display" --instance 'ASSINATURA' --status
   ```

Se a sessão não aparecer na listagem, veja o log do Hyprland ou inicie uma sessão a partir do gerenciador de login. Se o Doctor apontar preferências inválidas, mova o arquivo para uma cópia de segurança e reavalie com `--check display`. Um estado confirmado corrompido é ignorado durante a recuperação e pode ser substituído com uma nova confirmação válida.

## Arquitetura

1. O atalho global chama `redshift-display --cycle`. O launcher leve consulta a política do perfil e a seleção do UI Switch. A instância existente do Quickshell responde por um socket local com a assinatura do Hyprland no caminho. O IPC `redshiftDisplay` do Quickshell e o Fuzzel continuam disponíveis como fallback. Um lock da sessão coordena as tentativas e o Fuzzel.
2. O painel QML compartilhado recebe tokens, fontes e Material Symbols do frontend ativo. O observador adquire o lock de apresentação e libera a abertura antes de consultar a topologia. As opções ficam desabilitadas até receber o primeiro estado JSON válido. O observador acompanha os eventos e sai após o fechamento. O painel mantém uma superfície e a transfere se a tela de origem desaparecer.
3. Sob um lock por instância, o backend usa `hyprctl -j monitors all` para distinguir saídas ativas de conectadas e desativadas. A API Lua do Hyprland aplica as regras via `hyprctl eval`. O backend confirma a geometria, o espelhamento e o estado de energia no compositor antes de remover saídas excedentes.
4. O backend guarda o estado anterior em `$XDG_RUNTIME_DIR/redshift-display/<instância>/pending.json` e arma um processo temporário independente do QML. No Linux, o prazo usa `CLOCK_BOOTTIME` e, quando disponível na versão do Python, `timerfd`. Em hotplug, o rollback restaura as saídas anteriores que ainda correspondem à mesma identidade. Se nenhuma delas for utilizável, tenta uma topologia segura. O compositor mantém uma verificação de reserva e a rearma após reload quando a prévia continua válida. Se encontrar uma prévia abandonada, reverte.
5. O backend só grava `${XDG_STATE_HOME:-$HOME/.local/state}/redshift/display/confirmed.json` após confirmação e validação. A escrita atômica e restrita grava o layout e o token confirmado juntos. Assim, uma interrupção após a gravação pode concluir a confirmação sem reverter o vídeo. Cada compositor mantém sua própria referência em runtime. O próximo login carrega a última confirmação persistida. No reload, o Lua valida as regras do overlay contra os monitores em uso e preserva os atributos das regras originais carregadas pelo Hyprland.
6. Os eventos de monitor e reload do Hyprland são agrupados antes de disparar uma verificação. Durante o painel ou a confirmação, o backend usa também eventos DRM quando disponíveis para detectar saídas inicialmente desativadas. A recuperação continua ativa pelo compositor mesmo quando o painel fecha. O Guard mantém a supervisão existente e adia a contagem de falhas de IPC de frontend durante uma transição de tela.

[Monitores, modos e propriedades no Hyprland](https://wiki.hypr.land/configuring/core/monitors/) · [IPC e eventos](https://wiki.hypr.land/ipc/) · [Hyprctl e Lua](https://wiki.hypr.land/configuring/core/advanced-configuration/using-hyprctl/)

## Limitações

- O compositor renderiza o espelho a partir da fonte. Diferenças de proporção podem produzir faixas ou distorção. Uma tela 4K espelhando uma fonte 1080p continua limitada ao conteúdo renderizado em 1080p. Cada destino usa os modos e frequências que seu driver aceita. [Modos de monitor no Hyprland](https://wiki.hypr.land/configuring/core/monitors/modes/)
- GPU, driver, firmware do dock, MST, largura de banda, HDR, VRR e treinamento do link podem limitar modos aceitos. A validação confirma o estado relatado pelo compositor. A identidade de dois monitores sem número de série pode depender do conector. Um evento de hotplug pode chegar antes de o driver publicar todos os modos.
- Se outro gerenciador de telas mantiver uma regra concorrente pelo protocolo de gerenciamento de saídas Wayland, o Hyprland pode priorizá-la. O backend reverte se a geometria observada divergir. Encerre o gerenciador concorrente antes de repetir a operação.
- A falha de reativação headless observada no primeiro ensaio ficou sem reprodução no Hyprland 0.57.2 com Aquamarine 0.16.0. Em KWin virtual, `hl.monitor()` reativou uma saída headless e uma saída Wayland com as formas mínima e explícita da regra, com o Redshift Display ausente desse ensaio. Com o backend instalado e a saída headless autorizada em `allow_virtual`, a sequência `internal → external → mirror → extend → internal → external` funcionou. A origem da falha anterior permanece indeterminada.
- No fallback Fuzzel, linhas indisponíveis são identificadas e recusadas pelo backend. A confirmação informa o tempo disponível ao abrir e fecha quando expira. O painel nativo exibe a contagem regressiva em tempo real.
- Um monitor desligado por falha física, todos os cabos desconectados ou uma GPU sem saídas operacionais exigem recuperação da conexão. O atalho e o comando `--safe` operam nas saídas que o Hyprland ainda consegue acessar.

## Roteiro para validação física

Execute cada linha nos dois frontends onde houver suporte. Em cada topologia, confirme os quatro modos e a navegação por teclado, repita a recuperação com o Quickshell encerrado e confira se geometria, escala, rotação e taxa de atualização reaparecem depois de reload e novo login. Registre modelo da GPU e dos monitores, versão do driver e do Hyprland, cabo ou dock, comandos executados e o resultado observado na tela.

| Ambiente físico | Cobertura principal | Resultado físico |
| --- | --- | --- |
| Intel iGPU, painel eDP e HDMI | Segunda tela somente, remover o HDMI durante a confirmação e após confirmar, recuperar o eDP | Pendente |
| AMD Radeon, DisplayPort e HDMI | Duplicar e estender com resoluções e frequências diferentes, replug e DPMS | Pendente |
| NVIDIA com DRM/KMS, DisplayPort e HDMI | Reativar saída, validar taxas e verificar espelhamento com proporções distintas | Pendente |
| Notebook com GPUs híbridas e USB-C DP Alt Mode | Alternar entre telas ligadas a GPUs diferentes e suspender durante a prévia | Pendente |
| Dock USB-C/Thunderbolt com MST e duas saídas | Desacoplar e reacoplar o dock nos quatro modos, testar retorno depois de suspensão | Pendente |
| Dois monitores com escalas distintas e uma tela rotacionada | Verificar limites do layout, cursores, janelas e leitura da confirmação | Pendente |

Os ensaios atuais usam saídas virtuais. A VM Arch Linux do primeiro ensaio validou quatro modos, end-4 sem Caelestia e recuperação após remoção da saída externa virtual. O laboratório atual também confirmou os dois adaptadores, mudança de cores Material You com o painel aberto, Enter, Esc durante a aplicação e a confirmação, alternância com prévia pendente, reload e desconexão virtual. O Hyprland registrou os atalhos globais do repositório. O teclado virtual do laboratório entregou as teclas de navegação e confirmação ao painel. O atalho global também foi verificado em uma instalação hybrid em uso, com um painel eDP, entrada via uinput, ambos os frontends e o fallback Fuzzel. A matriz de conectores, GPUs e suspensão física permanece pendente.

## Validação de desempenho

O ensaio comparativo usou EndeavourOS no Intel Core i5-1335U, KWin 6.8.4 virtual, Hyprland 0.57.2 aninhado com duas saídas Wayland e Quickshell 0.3.2 com os adaptadores QML dos dois frontends. Cada versão teve 3 aberturas com um processo novo do Quickshell, 2 de aquecimento e 100 aberturas aquecidas por frontend. Na série fria, o teste já aguardava a publicação do endpoint pelo Quickshell. O p95 e p99 dessa série são interpolações de três amostras.

O cronômetro começa ao acionar pelo IPC do Hyprland a mesma ação que despacha `redshift-display --cycle`. O laboratório registra separadamente o evento de camada `openlayer` e o primeiro `frameSwapped` do QML com o painel visível. Esse último evento indica o primeiro frame entregue pelo cliente ao pipeline gráfico. A medição não inclui a negociação de sinal de vídeo nem a latência até os pixels de um monitor físico.

| Frontend e série | Primeiro frame antes, p50 / p95 / p99 | Primeiro frame depois, p50 / p95 / p99 |
| --- | ---: | ---: |
| end-4, aquecida | 649 / 693 / 718 ms | 223 / 265 / 278 ms |
| Caelestia Hybrid, aquecida | 626 / 685 / 717 ms | 250 / 285 / 302 ms |
| end-4, fria | 718 / 832 / 842 ms | 335 / 567 / 587 ms |
| Caelestia Hybrid, fria | 693 / 731 / 735 ms | 366 / 377 / 378 ms |

Medianas das etapas em aberturas aquecidas. Os valores não são aditivos porque algumas etapas ocorrem em paralelo e as medianas foram calculadas separadamente.

| Etapa | end-4, antes → depois | Caelestia Hybrid, antes → depois |
| --- | ---: | ---: |
| Evento no compositor até iniciar o launcher | 25,5 → 23,8 ms | 24,4 → 25,3 ms |
| Launcher Bash até executar o Python | 0,39 → 0,37 ms | 0,37 → 0,42 ms |
| Iniciar o interpretador do dispatcher | 41,6 → 32,5 ms | 39,6 → 35,6 ms |
| Importar módulos do dispatcher | 163,2 → 17,9 ms | 152,1 → 19,7 ms |
| Identificar a instância Hyprland | 0,24 → 0,07 ms | 0,22 → 0,07 ms |
| Ler a preferência de frontend | 0,22 → 0,13 ms | 0,21 → 0,14 ms |
| Preparar e adquirir o lock de despacho | 0,22 → 0,26 ms | 0,21 → 0,26 ms |
| IPC do dispatcher com o frontend | 85,5 → 10,9 ms | 81,6 → 17,2 ms |
| Instanciar o painel QML | 9 → 10 ms | 14 → 16 ms |
| Iniciar o observador e liberar a apresentação | 251 → 59 ms | 237 → 64 ms |
| Iniciar o observador completo | 235 → 193 ms | 221 → 202 ms |
| Consultar monitores | 13,9 → 13,3 ms | 12,7 → 14,3 ms |
| Acionamento até receber a topologia inicial | 592 → 311 ms | 562 → 337 ms |
| Acionamento até o registro da camada | 647 → 227 ms | 623 → 251 ms |
| Painel visível no QML até o primeiro frame | 57 → 60 ms | 59 → 67 ms |

O principal custo anterior era carregar os módulos transacionais no dispatcher e de novo no observador. O IPC original executava o cliente `qs` e normalmente concluía em menos de 90 ms. Nenhuma amostra esgotou o timeout de 450 ms. O socket local mantém 450 ms para o diálogo com cada candidato e preserva a rota de fallback. O backend continua consultando o compositor ao aplicar ou confirmar uma projeção.

O p95 aquecido ficou abaixo de 300 ms nos dois frontends. As medianas ainda excederam 200 ms. A inicialização dos dois processos a cada abertura, a obtenção do lock de apresentação e a entrega dos frames através do compositor aninhado explicam a diferença observada. O estado de monitor pode chegar depois do primeiro frame, período em que a interface mantém as opções desabilitadas.

| Ambiente | CPU ociosa, início → depois | RSS, início → depois | PSS, início → depois |
| --- | ---: | ---: | ---: |
| end-4 anterior | 0,00% → 0,00% | 319,30 → 316,27 MiB | 133,71 → 130,68 MiB |
| end-4 atual | 0,00% → 0,00% | 315,48 → 318,82 MiB | 116,57 → 120,11 MiB |
| Caelestia Hybrid anterior | 0,00% → 0,00% | 363,02 → 362,45 MiB | 168,81 → 168,24 MiB |
| Caelestia Hybrid atual | 0,00% → 0,00% | 356,40 → 356,01 MiB | 144,04 → 143,65 MiB |

CPU é o tempo de processo observado em duas janelas de 12 segundos por ensaio. RSS e PSS vêm de `/proc/<pid>/smaps_rollup` com o painel fechado. O maior crescimento de RSS dentro de uma série atual foi de 3,35 MiB. A inspeção encontrou zero processos filhos do Redshift Display nas janelas ociosas atuais dos dois adaptadores. O RSS pode incluir páginas compartilhadas e caches do Qt.

Para repetir os ensaios em uma sessão isolada, use um ambiente com KWin, Hyprland, Quickshell, `jq`, `wtype` e o plugin QML do Caelestia instalado. O teste de cor usa também `grim`. O diretório informado recebe os arquivos JSONL e os logs.

```bash
dbus-run-session -- tests/vm/display-profile.sh /tmp/display-profile
DISPLAY_LAB_MODE=interaction dbus-run-session -- tests/vm/display-profile.sh /tmp/display-interaction
DISPLAY_LAB_MODE=headless dbus-run-session -- tests/vm/display-profile.sh /tmp/display-headless
DISPLAY_LAB_MODE=headless-integration dbus-run-session -- tests/vm/display-profile.sh /tmp/display-headless-integration
```

## Revisão de segurança e recuperação

A revisão acompanhou os argumentos tipados do painel até a geração das regras Lua e os arquivos XDG. Verificou aquisição e liberação de locks, tokens vencidos ou de outra prévia, concorrência entre confirmação e hotplug, validação de conectores, sinais, perda do frontend, perda do worker e falhas de persistência. As transações usam lock exclusivo por sessão. O gravador de confirmações sempre adquire o lock exclusivo do arquivo de estado comum após o lock da sessão. O rollback recupera as regras sobreviventes antes de encerrar uma confirmação interrompida.

Os testes incluem encerramento do backend após a alteração no compositor simulado, perda do worker, disputa entre confirmação e desconexão, prazo vencido no relógio de boot, falha de escrita local depois de uma confirmação persistida e isolamento de sessões com nomes de conectores idênticos. A suspensão física consta no roteiro de hardware. A revisão defensiva do código não encontrou um caminho de injeção de Lua ou de comandos na superfície examinada.
