# sumire

Aplicativo independente de barra de menus para inferência local de texto com Qwen4 em Macs com Apple Silicon. Inclui Python e MLX e não requer oMLX instalado.

[English](README.md) · [日本語](README.ja.md) · [中文](README.zh.md) · [GitHub Releases](https://github.com/oriyu90/sumire/releases)

## Instalar a versão alpha

1. Coloque o DMG de teste para Apple Silicon e o arquivo SHA-256 na mesma pasta. Para a versão alpha.12, execute `shasum -a 256 -c sumire-0.1.0-alpha.12-arm64.dmg.sha256` nessa pasta.
2. Abra o DMG, arraste o **sumire** para **Aplicativos** e inicie-o. O app tem **assinatura ad-hoc, sem assinatura Developer ID e sem notarização**. O macOS pode bloquear a primeira abertura. Se confiar na origem do download, use **Ajustes do Sistema → Privacidade e Segurança → Abrir Mesmo Assim**, caso a opção apareça. Não desative o Gatekeeper.
3. Na primeira inicialização, escolha o idioma da interface. A escolha é salva ao concluir a configuração.
4. No assistente, escolha [oQ4e-mtp (35,2 GB)](https://huggingface.co/studio-rizi/Qwen4-35B-A3B-Uncensored-oQ4e-mtp) ou [oQ2.5e-mtp (27,8 GB)](https://huggingface.co/studio-rizi/Qwen4-35B-A3B-Uncensored-oQ2.5e-mtp). Em **Escolher pasta do modelo…**, selecione uma pasta vazia para o download ou use um modelo compatível no local original, sem copiar. Os downloads com local personalizado ficam na subpasta `sumire-models`.
5. Clique em **Iniciar download e continuar**. Durante o download, avance pelas páginas de configuração, sem seções recolhidas. Confira e configure os parâmetros de geração, o prefill, os caches, a concorrência e a fila, o endereço, a porta e a chave de API, além do MTP (padrão **OFF**) e da inicialização automática. Em caso de falha no download, você pode tentar novamente sem perder as opções. Depois de clicar em **Confirmar configuração**, o app testa a geração quando o modelo estiver pronto. **Cancelar** descarta as opções ainda não salvas e volta à escolha de idioma, sem apagar modelos existentes ou já baixados.

O alvo é Apple Silicon com macOS 15 ou posterior. A inferência e o DMG foram testados num MacBook Pro com M1 Max, 64 GB e macOS 27.0.1. Esses testes não qualificam versões anteriores nem outros equipamentos.

## Conectar à API

URL base padrão: `http://127.0.0.1:8124/v1`. ID do modelo: `oq4e` ou `oq2_5e`, conforme sua escolha. Copie a chave em **Configurações → Conexão**. O subconjunto de texto oferece Chat Completions, Completions, Messages e Responses sem estado, em JSON e SSE, além de `/health` e `/v1/models`. A compatibilidade com as APIs da OpenAI e da Anthropic não é completa.

O sumire permanece na barra de menus após fechar a janela, sem ícone no Dock. Nas configurações, é possível controlar a inicialização, a exibição da pasta do modelo, o MTP, a porta da API e consultar a conexão e o estado do serviço. Alterações na porta ou no MTP valem na próxima inicialização do serviço. O aplicativo não guarda transcrições. O cache SSD opcional retém estado de prefill derivado dos prompts; desativá-lo não apaga os arquivos existentes. Os caches Hot/SSD e várias gerações simultâneas estão disponíveis com o MTP desligado. Manter N-gram na RAM exige 96 GB de memória unificada. O acesso pela rede local vem desativado e usa HTTP autenticado sem TLS; habilite-o apenas em redes de confiança.

O contexto total inclui a entrada formatada e a saída solicitada. Ambos os modelos Qwen4 35B declaram um limite de **1.048.576 tokens**. O intervalo configurável é **262.144 a 1.048.576**, com padrão de 262.144. Valores antigos abaixo do mínimo sobem para 262.144 ao carregar. Altere o limite no assistente ou em **Configurações → Geração → Contexto** e reinicie o processo de inferência. O limite declarado não garante que todo Mac consiga processar essa extensão.

Por padrão, a resposta pode usar todo o espaço restante após formatar a entrada. Os limites não migrados de 4.096 ou 131.072 são tratados como padrões antigos; outros limites personalizados são mantidos. Um limite explícito que não caiba é recusado, sem truncar a entrada.

## Escopo e suporte

Esta versão **alpha oferece apenas texto com Qwen4**, usando um modelo por vez. Não inclui suporte a chamadas de ferramentas, entrada multimodal, quantização do cache KV, armazenamento separado de N-gram, atualização automática ou assistente de remoção completa. [Limitações conhecidas](docs/release/known-limitations.md) · [Instruções de compilação](packaging/README.md)

Desenvolvedor: **Yuki_Orita** · [Discord](https://discord.gg/x7KXhNTD8M) · [X](https://x.com/InovateofRIZI)

## Licença

Derivado de [jundot/omlx v0.8.5](https://github.com/jundot/omlx), com modificações. A licença Apache-2.0 e os avisos originais são preservados. [Licença](LICENSE) · [Avisos de terceiros](THIRD_PARTY_NOTICES.md) · [Versão de origem](upstream.lock.json)
