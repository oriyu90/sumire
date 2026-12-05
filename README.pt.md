<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/icon-rounded-dark.svg" width="140">
    <source media="(prefers-color-scheme: light)" srcset="docs/images/icon-rounded-light.svg" width="140">
    <img alt="sumire" src="docs/images/icon-rounded-light.svg" width="140">
  </picture>
</p>

<h1 align="center">sumire</h1>
<p align="center"><b>Um app de menu bar para inferência local de Qwen4 no Mac</b><br>Inferência de LLM com MLX, gerenciada inteiramente pela menu bar.</p>

<p align="center">
  <img src="https://img.shields.io/badge/license-Apache%202.0-blue" alt="License">
  <img src="https://img.shields.io/badge/platform-Apple%20Silicon-black?logo=apple" alt="Apple Silicon">
  <img src="https://img.shields.io/badge/OS-macOS%2015%2B-lightgrey" alt="macOS 15+">
</p>

<p align="center">
  <a href="README.md">English</a> ·
  <a href="README.ja.md">日本語</a> ·
  <a href="README.zh.md">中文</a>
</p>

**sumire** é um app independente de menu bar do macOS (sem ícone no Dock) que
executa [Qwen4-35B-A3B](https://huggingface.co/studio-rizi) localmente com
[MLX](https://github.com/ml-explore/mlx) e expõe uma API compatível com
OpenAI. É um produto separado derivado do
[oMLX](https://github.com/jundot/omlx) v0.8.5 — veja
[Licença](#licença) abaixo.

## Modelos

sumire suporta exatamente duas variants de modelo, ambas de
`studio-rizi` no Hugging Face:

| Variant | Repositório | Status | Tamanho |
|---|---|---|---|
| **oQ4e-mtp** | `studio-rizi/Qwen4-35B-A3B-Uncensored-oQ4e-mtp` | Oficial, revision verificada | ~35 GB |
| **oQ2.5e-mtp** | `studio-rizi/Qwen4-35B-A3B-Uncensored-oQ2.5e-mtp` | **Não verificada** (revision pendente) | — |

Ambas as variants incluem MTP (multi-token prediction). O modelo é baixado na
primeira configuração e salvo no diretório próprio do sumire dentro do
Application Support; o sumire não lê nem escreve dados, caches ou modelos do
oMLX.

## Requisitos

- Mac com Apple Silicon
- macOS 15 ou posterior
- ~35 GB de espaço livre em disco para o modelo oQ4e-mtp (mais espaço de cache)

A base de desenvolvimento é um MacBook Pro com M1 Max / 64 GB.

## Instalação

1. Baixe `sumire-<version>-arm64.dmg` em
   [GitHub Releases](https://github.com/oriyu90/sumire/releases).
2. Abra o DMG e arraste o **sumire** para a pasta **Aplicativos**.
3. Inicie o sumire pelos Aplicativos.

O sumire aparece apenas na **menu bar** — não há ícone no Dock nem janela
principal até você abrir as Configurações pelo ícone da menu bar.

> **Primeira inicialização:** os builds alpha são **assinados ad-hoc e não
> notarizados** (ainda sem assinatura Developer ID e sem notarização). Na
> primeira vez, o macOS pode bloquear o app. Permita uma vez em **Ajustes do
> Sistema → Privacidade e Segurança** ("Abrir Assim mesmo"), ou clique com o
> botão direito no app em Aplicativos e escolha **Abrir**.

## Conexão

O sumire serve uma API compatível com OpenAI em:

```
http://127.0.0.1:8124/v1
```

A chave de API é gerada durante a configuração. Como o sumire não tem ícone
no Dock, copie a chave no painel **Conexão** das Configurações (ícone da menu
bar → Configurações).

```bash
curl http://127.0.0.1:8124/v1/chat/completions \
  -H "Authorization: Bearer YOUR_API_KEY" \
  -H "Content-Type: application/json" \
  -d '{
    "model": "oq4e",
    "messages": [{"role": "user", "content": "Hello!"}]
  }'
```

Qualquer cliente compatível com OpenAI funciona: aponte a base URL para
`http://127.0.0.1:8124/v1` e use a chave das Configurações.

## Configurações

Abra as configurações pelo ícone da menu bar. As Configurações cobrem:

- **Geral** — idioma, comportamento de inicialização
- **Modelo e armazenamento** — variant do modelo, download/importação,
  local de armazenamento (incluindo um volume SSD externo)
- **Memória** — orçamento de memória de inferência
- **Cache** — cache de prefixos e armazenamento de cache
- **Geração** — MTP **OFF / ON** e configurações de geração
- **Conexão** — endpoint da API, porta e a chave de API (copie aqui)
- **Status e manutenção** — estado do runtime, logs/diagnóstico, atualizações
  e exclusão completa

## Política de logs

O sumire é silencioso por design: **durante o funcionamento normal nada é
gravado em disco como log**. Requisições, tokens, prompts e respostas não são
salvos. Apenas falhas que exigem atenção são registradas, como eventos
estruturados pequenos com limite estrito de tamanho (no máximo alguns MB).
Uma sessão de diagnóstico manual com limite pode ser iniciada nas
Configurações quando você precisar de mais detalhes.

## Exclusão completa

O sumire possui seu próprio diretório de dados e pode remover tudo que
criou — modelos, configuração, caches e eventos — deixando o oMLX e o resto
do sistema intactos. (Neste alpha o helper dedicado de exclusão completa
ainda não está implementado; veja
[Limitações conhecidas](#limitações-conhecidas-alpha).)

## Suporte

- Discord: <https://discord.gg/x7KXhNTD8M>
- X: <https://x.com/InovateofRIZI>

## Limitações conhecidas (alpha)

O sumire está no estágio de desenvolvimento **`v0.1.0-alpha.1`**. Lacunas
conhecidas:

- Armazenamento separado para N-gram: não implementado
- Quantização do cache KV: não implementada
- Modo RAM para Macs de classe 96 GB: não verificado
- Inferência ponta a ponta com o modelo real: ainda não verificada
- Variant oQ2.5e-mtp: revision não verificada
- Localização: 6 locales-alvo, ainda incompleta
- Helper de exclusão completa: não implementado
- Sem interface web de administração e sem criação de quantizações
  (diferente do oMLX upstream)

Detalhes: [docs/release/known-limitations.md](docs/release/known-limitations.md).

## Licença

O sumire é derivado da mesma linha de produto do
[jundot/omlx](https://github.com/jundot/omlx) **v0.8.5** e mantém sua
licença **Apache-2.0**, **com modificações**. Os direitos autorais e avisos
upstream são preservados; as mudanças estão documentadas no repositório
(`upstream.lock.json`, `docs/decisions/`). Veja [LICENSE](LICENSE) e
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

Os builds de distribuição são assinados ad-hoc e não notarizados neste
estágio.
