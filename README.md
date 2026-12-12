# SPIGAA

<p align="center">
  <img src="icon.svg" alt="SPIGAA App Icon" width="160" />
</p>
<p align="center">
  <strong>Um cliente independente para acessar suas informações acadêmicas do IFSC.</strong>
</p>
<p align="center">
  <img src="https://img.shields.io/badge/Flutter-Framework-02569B?logo=flutter&logoColor=white" alt="Flutter" />
  <img src="https://img.shields.io/badge/Dart-Language-0175C2?logo=dart&logoColor=white" alt="Dart" />
  <a href="https://www.codefactor.io/repository/github/spigaa/spigaa"><img src="https://www.codefactor.io/repository/github/spigaa/spigaa/badge" alt="CodeFactor" /></a>
  <img src="https://img.shields.io/badge/License-GPL--3.0-blue.svg" alt="GPL-3.0" />
</p>

---

## Sobre o projeto

O **SPIGAA** é um cliente Flutter não oficial que reúne informações estudantis disponibilizadas pelos serviços do SIGAA do Instituto Federal de Santa Catarina (IFSC).

A proposta é oferecer uma experiência centralizada e acessível para consultar informações acadêmicas, acompanhar atividades e visualizar dados da vida estudantil.

> Este projeto é independente e não possui vínculo, afiliação ou endosso do IFSC ou do SIGAA.

## Funcionalidades

### Informações acadêmicas

- Informações de perfil e matrícula.
- Consulta de notas e resumo acadêmico.
- Horários das aulas.
- Resumo de frequência de todas as turmas em uma única tela.

### Integração com o SIGAA

- Frequência das disciplinas.
- Atividades acadêmicas.
- Notícias e comunicados.
- Arquivos disponibilizados pelas turmas.

### Integração com o sistema

- Widgets de horários para as telas iniciais do Android e iOS.
- Comunicação direta com os serviços de autenticação, API do "meu IFSC" e SIGAA.

### Ações acadêmicas

O aplicativo permite interagir com determinados recursos do SIGAA:

- O envio de tarefas e questionários depende de uma ação explícita do usuário.
- Para responder um questionário, é necessário aceitar um aviso de risco antes de iniciar a tentativa.
- O envio da tentativa exige confirmação explícita.

---

## Desenvolvimento

### Requisitos

- Flutter SDK em uma versão compatível com o projeto.
- Dart SDK correspondente à versão do Flutter.

### Configuração

Clone o repositório e instale as dependências:

```bash
git clone https://github.com/SPIGAA/SPIGAA.git
cd SPIGAA

flutter pub get
```

### Executar

```bash
flutter run
```

### Verificações

Execute a análise estática e os testes:

```bash
flutter analyze
flutter test
```

### Testes e diagnósticos

Os testes comuns utilizam dados sintéticos e não realizam login no SIGAA.

Os diagnósticos opcionais disponíveis em `tool/` podem se conectar aos serviços do IFSC e exigem as seguintes variáveis de ambiente:

```bash
SIGAA_USERNAME
SIGAA_PASSWORD
```

**Atenção:** esses diagnósticos utilizam credenciais reais. Execute-os somente quando necessário e em um ambiente seguro.

---

## Documentação

A documentação técnica, os guias de desenvolvimento e a lista de verificação para publicação estão disponíveis em [docs/README.md](docs/README.md).

## Privacidade

A privacidade dos dados acadêmicos é importante.

Consulte [PRIVACY.md](PRIVACY.md) para conhecer:

- Os fluxos de dados do aplicativo.
- As informações armazenadas localmente.
- O comportamento relacionado à comunicação com os serviços externos.

Antes de distribuir uma versão, revise o aviso de privacidade correspondente à versão pretendida e às políticas atuais dos provedores.

## Suporte

Encontrou um problema ou deseja sugerir uma melhoria?

Relate o problema ou sugestão pelo [GitHub Issues](https://github.com/SPIGAA/SPIGAA/issues).

## Licença

O SPIGAA é distribuído sob os termos da **GNU General Public License v3.0 somente (GPL-3.0-only)**.

Consulte o arquivo [LICENSE](LICENSE) para acessar o texto completo da licença.

A fonte **Archivo Black**, incluída no projeto, possui um aviso de licença OFL próprio em `licenses/`.

A GPL exige que obras derivadas distribuídas cumpram seus termos. A incorporação deste código em um aplicativo oficial proprietário exigiria uma licença separada dos respectivos detentores dos direitos autorais.

---

<p align="center">
  Feito com Flutter para a comunidade acadêmica do IFSC.
</p>
