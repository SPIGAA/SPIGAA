# SPIGAA

Um cliente Flutter não oficial para consultar informações estudantis disponíveis pelos serviços do
SIGAA do IFSC. É um projeto independente e **não é afiliado nem endossado pelo IFSC ou pelo SIGAA**.

## Funcionalidades

- Informações de perfil e matrícula
- Horários das aulas e widgets para a tela inicial do Android e iOS
- Notas e resumo acadêmico
- Informações do SIGAA clássico, incluindo frequência, atividades, notícias e arquivos das turmas;
  o envio de tarefas e questionários exige uma ação explícita do usuário; responder um questionário exige aceitar um aviso de risco antes de iniciar a tentativa e confirmar o envio

O aplicativo se comunica diretamente com os serviços de autenticação, API e SIGAA do IFSC.
O uso está sujeito aos termos e à disponibilidade desses serviços.

## Desenvolvimento

É necessário ter uma versão compatível do Flutter SDK. Na raiz do projeto, execute:

```sh
flutter pub get
flutter analyze
flutter test
flutter run
```

Os testes comuns usam dados sintéticos e não fazem login no SIGAA. Os diagnósticos opcionais em
`tool/` exigem as variáveis de ambiente `SIGAA_USERNAME` e `SIGAA_PASSWORD` e se conectam ao IFSC.

## Documentação

Os guias técnicos e a lista de publicação estão em [`docs/README.md`](docs/README.md).

## Privacidade

Consulte [PRIVACY.md](PRIVACY.md) para conhecer os fluxos de dados e o armazenamento local do
aplicativo. Antes de distribuir, revise o aviso de privacidade de acordo com a versão pretendida e
com as políticas atuais do provedor.

## Suporte

Relate problemas do projeto pelo [GitHub Issues](https://github.com/Sligaa/sigaa_flutter/issues).

## Licença

Este projeto está licenciado sob a [Licença Pública Geral GNU, versão 3 somente](LICENSE). A fonte
Archivo Black incluída no projeto tem um aviso OFL próprio em `licenses/`. A GPL exige que obras
derivadas distribuídas cumpram seus termos; um aplicativo oficial proprietário precisaria de uma
licença separada dos detentores dos direitos autorais pertinentes para incorporar este código.

O script `install.sh` é apenas um auxiliar para instalar o aplicativo em um emulador local; não é um
processo de assinatura ou lançamento para produção.
