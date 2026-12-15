# Redshift Display

Use **Super + P** para abrir a projeção na tela com foco. Pressione novamente para avançar entre as opções disponíveis. As setas também mudam a seleção. Enter ou clique aplica uma prévia. Esc fecha o painel e, durante a confirmação, reverte a prévia. O modo atual aparece marcado. Com uma única saída disponível, o painel mantém as quatro opções visíveis e desabilita as três incompatíveis.

| Modo | Identificador | Resultado |
| --- | --- | --- |
| Tela do computador somente | `internal` | Usa a tela integrada ou a saída principal identificada. |
| Duplicar | `mirror` | Espelha a principal nos destinos selecionados usando o Hyprland. |
| Estender | `extend` | Cria áreas independentes em todas as saídas elegíveis. |
| Segunda tela somente | `external` | Verifica os destinos externos antes de desligar a principal. |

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

`--mode` abre uma prévia de 15 segundos, inclusive quando acionado pelo terminal. Use `--confirm` dentro dessa janela para gravar a configuração. `--restore` reverte uma prévia ou, fora dela, reaplica a última projeção confirmada compatível com os conectores presentes. `--safe` garante uma saída independente disponível e suspende a reaplicação automática na sessão atual. Uma nova confirmação ou uma restauração explícita encerra essa suspensão. Ao desconectar o último destino de **Segunda tela somente**, o backend recupera uma saída e evita trocar para a tela externa automaticamente na mesma sessão.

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

1. O atalho global chama o dispatcher `redshift-display --cycle`. O dispatcher verifica a política do perfil, o frontend indicado no estado do UI Switch e a resposta do endpoint `redshiftDisplay` no Quickshell. Um lock de seletor coordena o IPC e o fallback Fuzzel.
2. O painel QML compartilhado recebe tokens, fontes e Material Symbols do frontend ativo. É carregado ao abrir. O processo temporário de observação entrega JSON ao painel e sai ao fechar. A interface mantém uma única superfície, com atualização de tela quando a superfície original deixa de existir.
3. Sob um lock por instância, o backend usa `hyprctl -j monitors all` para distinguir saídas ativas de conectadas e desativadas. A API Lua do Hyprland aplica as regras via `hyprctl eval`. O backend confirma a geometria, o espelhamento e o estado de energia no compositor antes de remover saídas excedentes.
4. O backend guarda o estado anterior em `$XDG_RUNTIME_DIR/redshift-display/<instância>/pending.json` e arma um processo temporário e independente. O processo aguarda o prazo ou mudanças de topologia. Se houver desconexão, recupera uma saída disponível quando a configuração anterior deixou de ser aplicável. O Lua do compositor também agenda uma verificação de prazo, independente do painel.
5. O backend só grava `${XDG_STATE_HOME:-$HOME/.local/state}/redshift/display/confirmed.json` após confirmação e validação. A gravação é atômica, com acesso restrito. O módulo Lua valida o overlay da sessão antes de reaplicá-lo durante reload. No próximo login, os eventos do compositor iniciam a reaplicação do estado confirmado. O backend combina os ajustes de projeção com os atributos das regras originais carregadas pelo Hyprland.
6. Os eventos de monitor e reload do Hyprland são agrupados antes de disparar uma verificação. Durante o painel ou a confirmação, o backend usa também eventos DRM quando disponíveis para detectar saídas inicialmente desativadas. A recuperação continua ativa pelo compositor mesmo quando o painel fecha. O Guard mantém a supervisão existente e adia a contagem de falhas de IPC de frontend durante uma transição de tela.

[Monitores, modos e propriedades no Hyprland](https://wiki.hypr.land/configuring/core/monitors/) · [IPC e eventos](https://wiki.hypr.land/ipc/) · [Hyprctl e Lua](https://wiki.hypr.land/configuring/core/advanced-configuration/using-hyprctl/)

## Limitações

- O compositor renderiza o espelho a partir da fonte. Diferenças de proporção podem produzir faixas ou distorção. Uma tela 4K espelhando uma fonte 1080p continua limitada ao conteúdo renderizado em 1080p. Cada destino usa os modos e frequências que seu driver aceita. [Modos de monitor no Hyprland](https://wiki.hypr.land/configuring/core/monitors/modes/)
- GPU, driver, firmware do dock, MST, largura de banda, HDR, VRR e treinamento do link podem limitar modos aceitos. A validação confirma o estado relatado pelo compositor. A identidade de dois monitores sem número de série pode depender do conector. Um evento de hotplug pode chegar antes de o driver publicar todos os modos.
- Se outro gerenciador de telas mantiver uma regra concorrente pelo protocolo de gerenciamento de saídas Wayland, o Hyprland pode priorizá-la. O backend reverte se a geometria observada divergir. Encerre o gerenciador concorrente antes de repetir a operação.
- O backend headless do Hyprland 0.57.2 não reativou uma saída headless previamente desativada no teste. A transação reverteu. As duas saídas Wayland virtuais aceitaram as transições.
- No fallback Fuzzel, linhas indisponíveis são identificadas e recusadas pelo backend. A confirmação informa o tempo disponível ao abrir e fecha quando expira. O painel nativo exibe a contagem regressiva em tempo real.
- Um monitor desligado por falha física, todos os cabos desconectados ou uma GPU sem saídas operacionais exigem recuperação da conexão. O atalho e o comando `--safe` operam nas saídas que o Hyprland ainda consegue acessar.

## Validação de desempenho

Medição no EndeavourOS com Intel Core i5-1335U, Hyprland 0.57.2 e Quickshell 0.3.2. Os adaptadores dos dois frontends rodaram em um Hyprland aninhado com duas saídas Wayland virtuais. Foram feitas duas aberturas de aquecimento e 20 medições por frontend, do início do dispatcher até o registro da superfície pelo Hyprland. O ensaio ocorreu com a suíte e a preparação da VM em execução. Não houve negociação de sinal físico.

| Adaptador | Latência mediana | Latência p95 | CPU ociosa antes/depois | Variação de RSS ao fechar |
| --- | ---: | ---: | ---: | ---: |
| end-4 | 638 ms | 688 ms | 0,00% / 0,00% | +0,45 MiB |
| Caelestia Hybrid | 651 ms | 711 ms | 0,00% / 0,00% | −2,22 MiB |

Na amostra, a latência excedeu a meta preliminar de 200 ms. A CPU é a do processo do frontend em janelas de 12 segundos e o RSS compara o estado ocioso antes da primeira abertura com o estado após os ciclos. Uma variação negativa de RSS reflete a medição do processo, incluindo o alocador e caches. Os números têm validade para o ambiente ensaiado.

O teste aninhado também exercitou os quatro modos, confirmação, reload durante a prévia, Enter, Esc, timeout sem frontend e recuperação após remoção da última saída externa virtual. A combinação global injetada por teclado virtual não foi reproduzida nesse ambiente. Os testes automatizados cobrem o registro do atalho e o despacho repetido com IPC simulado. A validação física ainda depende de GPUs, docks, monitores, teclados e taxas de atualização reais.

Uma VM Arch Linux com Hyprland 0.57.2 aninhado em KWin confirmou os quatro modos, a abertura do painel end-4 sem Caelestia e a recuperação após remover a única saída externa virtual.
