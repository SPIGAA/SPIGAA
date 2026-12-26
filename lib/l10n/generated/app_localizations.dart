// ignore_for_file: deprecated_member_use
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;
import 'package:intl/intl.dart' as intl;

import 'app_localizations_en.dart';
import 'app_localizations_pt.dart';

// ignore_for_file: type=lint

/// Callers can lookup localized strings with an instance of AppLocalizations
/// returned by `AppLocalizations.of(context)`.
///
/// Applications need to include `AppLocalizations.delegate()` in their app's
/// `localizationDelegates` list, and the locales they support in the app's
/// `supportedLocales` list. For example:
///
/// ```dart
/// import 'generated/app_localizations.dart';
///
/// return MaterialApp(
///   localizationsDelegates: AppLocalizations.localizationsDelegates,
///   supportedLocales: AppLocalizations.supportedLocales,
///   home: MyApplicationHome(),
/// );
/// ```
///
/// ## Update pubspec.yaml
///
/// Please make sure to update your pubspec.yaml to include the following
/// packages:
///
/// ```yaml
/// dependencies:
///   # Internationalization support.
///   flutter_localizations:
///     sdk: flutter
///   intl: any # Use the pinned version from flutter_localizations
///
///   # Rest of dependencies
/// ```
///
/// ## iOS Applications
///
/// iOS applications define key application metadata, including supported
/// locales, in an Info.plist file that is built into the application bundle.
/// To configure the locales supported by your app, you’ll need to edit this
/// file.
///
/// First, open your project’s ios/Runner.xcworkspace Xcode workspace file.
/// Then, in the Project Navigator, open the Info.plist file under the Runner
/// project’s Runner folder.
///
/// Next, select the Information Property List item, select Add Item from the
/// Editor menu, then select Localizations from the pop-up menu.
///
/// Select and expand the newly-created Localizations item then, for each
/// locale your application supports, add a new item and select the locale
/// you wish to add from the pop-up menu in the Value field. This list should
/// be consistent with the languages listed in the AppLocalizations.supportedLocales
/// property.
abstract class AppLocalizations {
  AppLocalizations(String locale) : localeName = intl.Intl.canonicalizedLocale(locale.toString());

  final String localeName;

  static AppLocalizations of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations)!;
  }

  static const LocalizationsDelegate<AppLocalizations> delegate = _AppLocalizationsDelegate();

  /// A list of this localizations delegate along with the default localizations
  /// delegates.
  ///
  /// Returns a list of localizations delegates containing this delegate along with
  /// GlobalMaterialLocalizations.delegates.
  ///
  /// Additional delegates can be added by appending to this list in
  /// MaterialApp. This list does not have to be used at all if a custom list
  /// of delegates is preferred or required.
  static const List<LocalizationsDelegate<dynamic>> localizationsDelegates =
      <LocalizationsDelegate<dynamic>>[
        delegate,
        ...GlobalMaterialLocalizations.delegates,
      ];

  /// A list of this localizations delegate's supported locales.
  static const List<Locale> supportedLocales = <Locale>[Locale('en'), Locale('pt')];

  /// No description provided for @appTitle.
  ///
  /// In pt, this message translates to:
  /// **'Portal do Estudante'**
  String get appTitle;

  /// No description provided for @loginTagline.
  ///
  /// In pt, this message translates to:
  /// **'A revolução começa aqui'**
  String get loginTagline;

  /// No description provided for @loginSubtitle.
  ///
  /// In pt, this message translates to:
  /// **'Use seu usuário e senha do SIGAA'**
  String get loginSubtitle;

  /// No description provided for @loginUsernameLabel.
  ///
  /// In pt, this message translates to:
  /// **'Usuário'**
  String get loginUsernameLabel;

  /// No description provided for @loginUsernameRequired.
  ///
  /// In pt, this message translates to:
  /// **'Digite seu usuário'**
  String get loginUsernameRequired;

  /// No description provided for @loginPasswordLabel.
  ///
  /// In pt, this message translates to:
  /// **'Senha'**
  String get loginPasswordLabel;

  /// No description provided for @loginPasswordRequired.
  ///
  /// In pt, this message translates to:
  /// **'Digite sua senha'**
  String get loginPasswordRequired;

  /// No description provided for @loginShowPassword.
  ///
  /// In pt, this message translates to:
  /// **'Mostrar senha'**
  String get loginShowPassword;

  /// No description provided for @loginHidePassword.
  ///
  /// In pt, this message translates to:
  /// **'Ocultar senha'**
  String get loginHidePassword;

  /// No description provided for @loginButton.
  ///
  /// In pt, this message translates to:
  /// **'Entrar'**
  String get loginButton;

  /// No description provided for @loginConnecting.
  ///
  /// In pt, this message translates to:
  /// **'Entrando na sua conta...'**
  String get loginConnecting;

  /// No description provided for @restoreLoading.
  ///
  /// In pt, this message translates to:
  /// **'Restaurando sua sessão...'**
  String get restoreLoading;

  /// No description provided for @restoreFailureTitle.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível restaurar sua sessão'**
  String get restoreFailureTitle;

  /// No description provided for @restoreFailureMessage.
  ///
  /// In pt, this message translates to:
  /// **'Sua sessão salva continua disponível, mas não foi possível carregar seus dados. Verifique sua conexão e tente novamente.'**
  String get restoreFailureMessage;

  /// No description provided for @restoreViewCachedData.
  ///
  /// In pt, this message translates to:
  /// **'Ver dados salvos'**
  String get restoreViewCachedData;

  /// No description provided for @restoreSignInButton.
  ///
  /// In pt, this message translates to:
  /// **'Ir para o login'**
  String get restoreSignInButton;

  /// No description provided for @loginFailedTitle.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível entrar'**
  String get loginFailedTitle;

  /// No description provided for @widgetCleanupFailedTitle.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível limpar os widgets'**
  String get widgetCleanupFailedTitle;

  /// No description provided for @widgetCleanupFailedMessage.
  ///
  /// In pt, this message translates to:
  /// **'Você saiu da conta, mas os widgets ainda podem mostrar dados antigos. Tente limpar novamente.'**
  String get widgetCleanupFailedMessage;

  /// No description provided for @credentialCleanupFailedTitle.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível remover as credenciais do SIGAA'**
  String get credentialCleanupFailedTitle;

  /// No description provided for @credentialCleanupFailedMessage.
  ///
  /// In pt, this message translates to:
  /// **'O app não conseguiu excluir o usuário e a senha do SIGAA do armazenamento seguro. Tente novamente antes de entrar em um dispositivo compartilhado.'**
  String get credentialCleanupFailedMessage;

  /// No description provided for @loginSuccess.
  ///
  /// In pt, this message translates to:
  /// **'Bem-vindo, {name}!'**
  String loginSuccess(String name);

  /// No description provided for @detailsShow.
  ///
  /// In pt, this message translates to:
  /// **'Mais detalhes'**
  String get detailsShow;

  /// No description provided for @detailsHide.
  ///
  /// In pt, this message translates to:
  /// **'Ocultar detalhes'**
  String get detailsHide;

  /// No description provided for @detailsLogcat.
  ///
  /// In pt, this message translates to:
  /// **'Se precisar relatar um problema, envie esta mensagem.'**
  String get detailsLogcat;

  /// No description provided for @authNetwork.
  ///
  /// In pt, this message translates to:
  /// **'Sem conexão com a internet. Verifique sua rede e tente novamente.'**
  String get authNetwork;

  /// No description provided for @authUnreachable.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível conectar ao servidor. Verifique sua rede e tente novamente.'**
  String get authUnreachable;

  /// No description provided for @authTimeout.
  ///
  /// In pt, this message translates to:
  /// **'O servidor demorou para responder. Tente novamente em instantes.'**
  String get authTimeout;

  /// No description provided for @authTls.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível abrir uma conexão segura. Tente novamente.'**
  String get authTls;

  /// No description provided for @authBadCredentials.
  ///
  /// In pt, this message translates to:
  /// **'Usuário ou senha incorretos. Confira e tente novamente.'**
  String get authBadCredentials;

  /// No description provided for @authSession.
  ///
  /// In pt, this message translates to:
  /// **'Não conseguimos iniciar sua sessão. Tente novamente.'**
  String get authSession;

  /// No description provided for @authOauth.
  ///
  /// In pt, this message translates to:
  /// **'O acesso não foi autorizado. Tente novamente.'**
  String get authOauth;

  /// No description provided for @authServer.
  ///
  /// In pt, this message translates to:
  /// **'O servidor teve um problema. Tente novamente mais tarde.'**
  String get authServer;

  /// No description provided for @authApi.
  ///
  /// In pt, this message translates to:
  /// **'O serviço de dados teve um problema. Tente novamente mais tarde.'**
  String get authApi;

  /// No description provided for @authSessionExpired.
  ///
  /// In pt, this message translates to:
  /// **'Sua sessão terminou. Entre novamente.'**
  String get authSessionExpired;

  /// No description provided for @authUnknown.
  ///
  /// In pt, this message translates to:
  /// **'Algo deu errado. Tente novamente.'**
  String get authUnknown;

  /// No description provided for @navHome.
  ///
  /// In pt, this message translates to:
  /// **'Início'**
  String get navHome;

  /// No description provided for @navSchedule.
  ///
  /// In pt, this message translates to:
  /// **'Horários'**
  String get navSchedule;

  /// No description provided for @navGrades.
  ///
  /// In pt, this message translates to:
  /// **'Notas'**
  String get navGrades;

  /// No description provided for @navAttendance.
  ///
  /// In pt, this message translates to:
  /// **'Frequência'**
  String get navAttendance;

  /// No description provided for @overviewTitle.
  ///
  /// In pt, this message translates to:
  /// **'Início'**
  String get overviewTitle;

  /// No description provided for @overviewGreeting.
  ///
  /// In pt, this message translates to:
  /// **'Olá, {firstName}'**
  String overviewGreeting(String firstName);

  /// No description provided for @academicSummaryTitle.
  ///
  /// In pt, this message translates to:
  /// **'Resumo acadêmico'**
  String get academicSummaryTitle;

  /// No description provided for @academicIndicesTitle.
  ///
  /// In pt, this message translates to:
  /// **'Índices Acadêmicos'**
  String get academicIndicesTitle;

  /// No description provided for @integralizationsTitle.
  ///
  /// In pt, this message translates to:
  /// **'Integralizações'**
  String get integralizationsTitle;

  /// No description provided for @integralizationComplete.
  ///
  /// In pt, this message translates to:
  /// **'{percent}% integralizado'**
  String integralizationComplete(String percent);

  /// No description provided for @integralizationPendingRequired.
  ///
  /// In pt, this message translates to:
  /// **'CH obrigatória pendente'**
  String get integralizationPendingRequired;

  /// No description provided for @integralizationPendingElective.
  ///
  /// In pt, this message translates to:
  /// **'CH optativa pendente'**
  String get integralizationPendingElective;

  /// No description provided for @integralizationTotalHours.
  ///
  /// In pt, this message translates to:
  /// **'CH total do currículo'**
  String get integralizationTotalHours;

  /// No description provided for @profileTooltip.
  ///
  /// In pt, this message translates to:
  /// **'Perfil'**
  String get profileTooltip;

  /// No description provided for @todayClasses.
  ///
  /// In pt, this message translates to:
  /// **'Aulas de hoje'**
  String get todayClasses;

  /// No description provided for @overviewEmptyToday.
  ///
  /// In pt, this message translates to:
  /// **'Nenhuma aula hoje.'**
  String get overviewEmptyToday;

  /// No description provided for @labelEnrollment.
  ///
  /// In pt, this message translates to:
  /// **'Matrícula'**
  String get labelEnrollment;

  /// No description provided for @labelCourse.
  ///
  /// In pt, this message translates to:
  /// **'Curso'**
  String get labelCourse;

  /// No description provided for @labelPeriod.
  ///
  /// In pt, this message translates to:
  /// **'Período'**
  String get labelPeriod;

  /// No description provided for @labelUser.
  ///
  /// In pt, this message translates to:
  /// **'Usuário'**
  String get labelUser;

  /// No description provided for @scheduleTitle.
  ///
  /// In pt, this message translates to:
  /// **'Horários'**
  String get scheduleTitle;

  /// No description provided for @scheduleEmpty.
  ///
  /// In pt, this message translates to:
  /// **'Nenhuma aula neste dia.'**
  String get scheduleEmpty;

  /// No description provided for @gradesTitle.
  ///
  /// In pt, this message translates to:
  /// **'Notas'**
  String get gradesTitle;

  /// No description provided for @gradesEmpty.
  ///
  /// In pt, this message translates to:
  /// **'Nenhuma nota disponível.'**
  String get gradesEmpty;

  /// No description provided for @gradesUnlinked.
  ///
  /// In pt, this message translates to:
  /// **'Vincule o SIGAA para carregar suas notas.'**
  String get gradesUnlinked;

  /// No description provided for @gradesLoadingTitle.
  ///
  /// In pt, this message translates to:
  /// **'Carregando notas'**
  String get gradesLoadingTitle;

  /// No description provided for @gradesLoadingSubject.
  ///
  /// In pt, this message translates to:
  /// **'Carregando notas de {subject} ({current} de {total})'**
  String gradesLoadingSubject(String subject, int current, int total);

  /// No description provided for @gradesLoadingCount.
  ///
  /// In pt, this message translates to:
  /// **'Disciplinas carregadas: {completed} de {total}'**
  String gradesLoadingCount(int completed, int total);

  /// No description provided for @periodAverageTitle.
  ///
  /// In pt, this message translates to:
  /// **'Média do período'**
  String get periodAverageTitle;

  /// No description provided for @periodNoGrades.
  ///
  /// In pt, this message translates to:
  /// **'Nenhuma nota lançada até o momento.'**
  String get periodNoGrades;

  /// No description provided for @periodAverageOf.
  ///
  /// In pt, this message translates to:
  /// **'Média de {graded} de {total} disciplinas com nota'**
  String periodAverageOf(int graded, int total);

  /// No description provided for @gradesComputedSubjects.
  ///
  /// In pt, this message translates to:
  /// **'{count, plural, =1{1 disciplina calculada} other{{count} disciplinas calculadas}}'**
  String gradesComputedSubjects(int count);

  /// No description provided for @periodSimpleMeanNote.
  ///
  /// In pt, this message translates to:
  /// **'SIGAA não informa carga horária por disciplina, então a média é simples (disciplinas com peso igual).'**
  String get periodSimpleMeanNote;

  /// No description provided for @subjectNoGrades.
  ///
  /// In pt, this message translates to:
  /// **'Sem notas lançadas.'**
  String get subjectNoGrades;

  /// No description provided for @unitGradeLabel.
  ///
  /// In pt, this message translates to:
  /// **'Unidade {index} — {grade}'**
  String unitGradeLabel(int index, String grade);

  /// No description provided for @recoveryGradeLabel.
  ///
  /// In pt, this message translates to:
  /// **'Recuperação — {grade}'**
  String recoveryGradeLabel(String grade);

  /// No description provided for @gradesEvalWeight.
  ///
  /// In pt, this message translates to:
  /// **'{abbr} • peso {weight}'**
  String gradesEvalWeight(String abbr, String weight);

  /// No description provided for @computedUnitGrade.
  ///
  /// In pt, this message translates to:
  /// **'Média calculada: {value} (Σ nota×peso ÷ Σ peso)'**
  String computedUnitGrade(String value);

  /// No description provided for @gradesBadgePartial.
  ///
  /// In pt, this message translates to:
  /// **'parcial ({graded}/{total})'**
  String gradesBadgePartial(int graded, int total);

  /// No description provided for @gradesBadgeComputed.
  ///
  /// In pt, this message translates to:
  /// **'calculada'**
  String get gradesBadgeComputed;

  /// No description provided for @gradesBadgeProvisional.
  ///
  /// In pt, this message translates to:
  /// **'Provisória · API'**
  String get gradesBadgeProvisional;

  /// No description provided for @gradesProvisionalUnverified.
  ///
  /// In pt, this message translates to:
  /// **'Não confirmada pelo SIGAA'**
  String get gradesProvisionalUnverified;

  /// No description provided for @gradesPeriodProvisional.
  ///
  /// In pt, this message translates to:
  /// **'inclui notas provisórias (API)'**
  String get gradesPeriodProvisional;

  /// No description provided for @gradesOutOfTen.
  ///
  /// In pt, this message translates to:
  /// **'/10'**
  String get gradesOutOfTen;

  /// No description provided for @profileTitle.
  ///
  /// In pt, this message translates to:
  /// **'Perfil'**
  String get profileTitle;

  /// No description provided for @licensesButton.
  ///
  /// In pt, this message translates to:
  /// **'Licenças de código aberto'**
  String get licensesButton;

  /// No description provided for @serviceHealthTitle.
  ///
  /// In pt, this message translates to:
  /// **'Status dos serviços'**
  String get serviceHealthTitle;

  /// No description provided for @serviceHealthOverall.
  ///
  /// In pt, this message translates to:
  /// **'Visão geral'**
  String get serviceHealthOverall;

  /// No description provided for @serviceHealthRestApi.
  ///
  /// In pt, this message translates to:
  /// **'API Meu IFSC'**
  String get serviceHealthRestApi;

  /// No description provided for @serviceHealthSigaa.
  ///
  /// In pt, this message translates to:
  /// **'SIGAA'**
  String get serviceHealthSigaa;

  /// No description provided for @serviceHealthBackend.
  ///
  /// In pt, this message translates to:
  /// **'Servidor'**
  String get serviceHealthBackend;

  /// No description provided for @serviceHealthLevelUnknown.
  ///
  /// In pt, this message translates to:
  /// **'Não verificado'**
  String get serviceHealthLevelUnknown;

  /// No description provided for @serviceHealthLevelHealthy.
  ///
  /// In pt, this message translates to:
  /// **'Operacional'**
  String get serviceHealthLevelHealthy;

  /// No description provided for @serviceHealthLevelDegraded.
  ///
  /// In pt, this message translates to:
  /// **'Com instabilidade'**
  String get serviceHealthLevelDegraded;

  /// No description provided for @serviceHealthLevelUnavailable.
  ///
  /// In pt, this message translates to:
  /// **'Indisponível'**
  String get serviceHealthLevelUnavailable;

  /// No description provided for @serviceHealthLastChecked.
  ///
  /// In pt, this message translates to:
  /// **'Última verificação: {time}'**
  String serviceHealthLastChecked(String time);

  /// No description provided for @serviceHealthCheckBackend.
  ///
  /// In pt, this message translates to:
  /// **'Verificar servidor'**
  String get serviceHealthCheckBackend;

  /// No description provided for @serviceHealthOutcomeSuccess.
  ///
  /// In pt, this message translates to:
  /// **'Resposta recebida'**
  String get serviceHealthOutcomeSuccess;

  /// No description provided for @serviceHealthOutcomeExpectedEmpty.
  ///
  /// In pt, this message translates to:
  /// **'Sem resultados (normal)'**
  String get serviceHealthOutcomeExpectedEmpty;

  /// No description provided for @serviceHealthOutcomeAuthentication.
  ///
  /// In pt, this message translates to:
  /// **'Sessão expirada (401)'**
  String get serviceHealthOutcomeAuthentication;

  /// No description provided for @serviceHealthOutcomeAuthorization.
  ///
  /// In pt, this message translates to:
  /// **'Acesso negado (403)'**
  String get serviceHealthOutcomeAuthorization;

  /// No description provided for @serviceHealthOutcomeTimeout.
  ///
  /// In pt, this message translates to:
  /// **'Tempo esgotado'**
  String get serviceHealthOutcomeTimeout;

  /// No description provided for @serviceHealthOutcomeConnection.
  ///
  /// In pt, this message translates to:
  /// **'Falha de conexão'**
  String get serviceHealthOutcomeConnection;

  /// No description provided for @serviceHealthOutcomeServerError.
  ///
  /// In pt, this message translates to:
  /// **'Erro do servidor (5xx)'**
  String get serviceHealthOutcomeServerError;

  /// No description provided for @serviceHealthOutcomeParseError.
  ///
  /// In pt, this message translates to:
  /// **'Resposta inválida'**
  String get serviceHealthOutcomeParseError;

  /// No description provided for @serviceHealthOutcomeValidation.
  ///
  /// In pt, this message translates to:
  /// **'Validação do app'**
  String get serviceHealthOutcomeValidation;

  /// No description provided for @serviceHealthOutcomeClientError.
  ///
  /// In pt, this message translates to:
  /// **'Pedido recusado'**
  String get serviceHealthOutcomeClientError;

  /// No description provided for @serviceHealthOutcomeServiceDown.
  ///
  /// In pt, this message translates to:
  /// **'Serviço fora do ar'**
  String get serviceHealthOutcomeServiceDown;

  /// No description provided for @serviceHealthOutcomeUnknown.
  ///
  /// In pt, this message translates to:
  /// **'Falha desconhecida'**
  String get serviceHealthOutcomeUnknown;

  /// No description provided for @appearanceTitle.
  ///
  /// In pt, this message translates to:
  /// **'Aparência'**
  String get appearanceTitle;

  /// No description provided for @languageTitle.
  ///
  /// In pt, this message translates to:
  /// **'Idioma'**
  String get languageTitle;

  /// No description provided for @languageSystem.
  ///
  /// In pt, this message translates to:
  /// **'Sistema'**
  String get languageSystem;

  /// No description provided for @languagePortuguese.
  ///
  /// In pt, this message translates to:
  /// **'Português'**
  String get languagePortuguese;

  /// No description provided for @languageEnglish.
  ///
  /// In pt, this message translates to:
  /// **'English'**
  String get languageEnglish;

  /// No description provided for @themeSystem.
  ///
  /// In pt, this message translates to:
  /// **'Sistema'**
  String get themeSystem;

  /// No description provided for @themeLight.
  ///
  /// In pt, this message translates to:
  /// **'Claro'**
  String get themeLight;

  /// No description provided for @themeDark.
  ///
  /// In pt, this message translates to:
  /// **'Escuro'**
  String get themeDark;

  /// No description provided for @themeColorTitle.
  ///
  /// In pt, this message translates to:
  /// **'Cor do app'**
  String get themeColorTitle;

  /// No description provided for @themeColorGreen.
  ///
  /// In pt, this message translates to:
  /// **'Verde'**
  String get themeColorGreen;

  /// No description provided for @themeColorBlue.
  ///
  /// In pt, this message translates to:
  /// **'Azul'**
  String get themeColorBlue;

  /// No description provided for @themeColorPurple.
  ///
  /// In pt, this message translates to:
  /// **'Roxo'**
  String get themeColorPurple;

  /// No description provided for @themeColorOrange.
  ///
  /// In pt, this message translates to:
  /// **'Laranja'**
  String get themeColorOrange;

  /// No description provided for @themeColorRed.
  ///
  /// In pt, this message translates to:
  /// **'Vermelho'**
  String get themeColorRed;

  /// No description provided for @themeColorTeal.
  ///
  /// In pt, this message translates to:
  /// **'Verde-azulado'**
  String get themeColorTeal;

  /// No description provided for @themeColorPink.
  ///
  /// In pt, this message translates to:
  /// **'Rosa'**
  String get themeColorPink;

  /// No description provided for @themeColorIndigo.
  ///
  /// In pt, this message translates to:
  /// **'Índigo'**
  String get themeColorIndigo;

  /// No description provided for @logoutButton.
  ///
  /// In pt, this message translates to:
  /// **'Sair'**
  String get logoutButton;

  /// No description provided for @logoutDialogTitle.
  ///
  /// In pt, this message translates to:
  /// **'Sair da conta?'**
  String get logoutDialogTitle;

  /// No description provided for @logoutDialogMessage.
  ///
  /// In pt, this message translates to:
  /// **'Você precisará entrar novamente.'**
  String get logoutDialogMessage;

  /// No description provided for @dialogCancel.
  ///
  /// In pt, this message translates to:
  /// **'Cancelar'**
  String get dialogCancel;

  /// No description provided for @classicCardTitle.
  ///
  /// In pt, this message translates to:
  /// **'SIGAA'**
  String get classicCardTitle;

  /// No description provided for @classicCardDescription.
  ///
  /// In pt, this message translates to:
  /// **'Vincula o app ao SIGAA com suas credenciais salvas. As notas e outros recursos precisam desse vínculo.'**
  String get classicCardDescription;

  /// No description provided for @classicLinkButton.
  ///
  /// In pt, this message translates to:
  /// **'Vincular'**
  String get classicLinkButton;

  /// No description provided for @classicLinkedBadge.
  ///
  /// In pt, this message translates to:
  /// **'Vinculado'**
  String get classicLinkedBadge;

  /// No description provided for @classicScreenTitle.
  ///
  /// In pt, this message translates to:
  /// **'SIGAA'**
  String get classicScreenTitle;

  /// No description provided for @classicStatusOpening.
  ///
  /// In pt, this message translates to:
  /// **'Abrindo o SIGAA...'**
  String get classicStatusOpening;

  /// No description provided for @classicStatusWaiting.
  ///
  /// In pt, this message translates to:
  /// **'Aguardando a verificação de segurança...'**
  String get classicStatusWaiting;

  /// No description provided for @classicRelinkProgress.
  ///
  /// In pt, this message translates to:
  /// **'Reconectando ao SIGAA...'**
  String get classicRelinkProgress;

  /// No description provided for @classicRelinkFailed.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível reconectar automaticamente. Você pode tentar novamente manualmente.'**
  String get classicRelinkFailed;

  /// No description provided for @classicManualHint.
  ///
  /// In pt, this message translates to:
  /// **'Se pedir uma ação, toque no botão Entrar na página para continuar.'**
  String get classicManualHint;

  /// No description provided for @classicMissingCredentials.
  ///
  /// In pt, this message translates to:
  /// **'Suas credenciais não estão salvas. Saia da conta e entre novamente para vincular.'**
  String get classicMissingCredentials;

  /// No description provided for @classicError.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível abrir o SIGAA. Tente novamente.'**
  String get classicError;

  /// No description provided for @classicRelinkNeeded.
  ///
  /// In pt, this message translates to:
  /// **'A sessão do SIGAA expirou. Vincule novamente.'**
  String get classicRelinkNeeded;

  /// No description provided for @classicFetchError.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível carregar do SIGAA. Tente novamente.'**
  String get classicFetchError;

  /// No description provided for @classicCacheTitle.
  ///
  /// In pt, this message translates to:
  /// **'Cache local (SIGAA)'**
  String get classicCacheTitle;

  /// No description provided for @classicCacheDescription.
  ///
  /// In pt, this message translates to:
  /// **'Dados acadêmicos salvos do SIGAA para acesso offline e sincronização em segundo plano.'**
  String get classicCacheDescription;

  /// No description provided for @classicCacheStatusIdle.
  ///
  /// In pt, this message translates to:
  /// **'Nenhum cache'**
  String get classicCacheStatusIdle;

  /// No description provided for @classicCacheStatusRefreshing.
  ///
  /// In pt, this message translates to:
  /// **'Atualizando...'**
  String get classicCacheStatusRefreshing;

  /// No description provided for @classicCacheStatusSuccess.
  ///
  /// In pt, this message translates to:
  /// **'Atualizado'**
  String get classicCacheStatusSuccess;

  /// No description provided for @classicCacheStatusPartial.
  ///
  /// In pt, this message translates to:
  /// **'Parcial'**
  String get classicCacheStatusPartial;

  /// No description provided for @classicCacheStatusFailed.
  ///
  /// In pt, this message translates to:
  /// **'Falhou'**
  String get classicCacheStatusFailed;

  /// No description provided for @classicCacheStatusAuthRequired.
  ///
  /// In pt, this message translates to:
  /// **'Requer login no SIGAA'**
  String get classicCacheStatusAuthRequired;

  /// No description provided for @classicCacheStatusStale.
  ///
  /// In pt, this message translates to:
  /// **'Desatualizado'**
  String get classicCacheStatusStale;

  /// No description provided for @classicCacheStatusFresh.
  ///
  /// In pt, this message translates to:
  /// **'Atual'**
  String get classicCacheStatusFresh;

  /// No description provided for @classicCacheLastSync.
  ///
  /// In pt, this message translates to:
  /// **'Última sincronização: {time}'**
  String classicCacheLastSync(Object time);

  /// No description provided for @classicCacheNeverSynced.
  ///
  /// In pt, this message translates to:
  /// **'Nunca sincronizado'**
  String get classicCacheNeverSynced;

  /// No description provided for @classicCacheRefreshButton.
  ///
  /// In pt, this message translates to:
  /// **'Atualizar agora'**
  String get classicCacheRefreshButton;

  /// No description provided for @classicCacheChangesDetected.
  ///
  /// In pt, this message translates to:
  /// **'{count} mudança(s) detectada(s)'**
  String classicCacheChangesDetected(Object count);

  /// No description provided for @classicCacheClearButton.
  ///
  /// In pt, this message translates to:
  /// **'Limpar cache'**
  String get classicCacheClearButton;

  /// No description provided for @backgroundExecutionTitle.
  ///
  /// In pt, this message translates to:
  /// **'A sincronização em segundo plano pode atrasar'**
  String get backgroundExecutionTitle;

  /// No description provided for @backgroundExecutionDescription.
  ///
  /// In pt, this message translates to:
  /// **'A otimização de bateria do Android pode adiar sincronizações do cache e atualizações de widgets. Permitir que o SPIGAA seja executado em segundo plano é opcional e pode reduzir atrasos; a sincronização horária continua funcionando se você recusar, mas o Android pode executá-la com menos frequência.'**
  String get backgroundExecutionDescription;

  /// No description provided for @backgroundExecutionAllow.
  ///
  /// In pt, this message translates to:
  /// **'Permitir atividade em segundo plano'**
  String get backgroundExecutionAllow;

  /// No description provided for @backgroundExecutionAllowedTitle.
  ///
  /// In pt, this message translates to:
  /// **'Atividade em segundo plano permitida'**
  String get backgroundExecutionAllowedTitle;

  /// No description provided for @classicCacheBackgroundNotificationTitle.
  ///
  /// In pt, this message translates to:
  /// **'Atualizando o cache do SIGAA'**
  String get classicCacheBackgroundNotificationTitle;

  /// No description provided for @classicCacheBackgroundNotificationText.
  ///
  /// In pt, this message translates to:
  /// **'Sincronizando seus dados acadêmicos em segundo plano.'**
  String get classicCacheBackgroundNotificationText;

  /// No description provided for @classicCacheBackgroundNotificationChannelName.
  ///
  /// In pt, this message translates to:
  /// **'Sincronização do cache do SIGAA'**
  String get classicCacheBackgroundNotificationChannelName;

  /// No description provided for @classicSyncProgressPreparing.
  ///
  /// In pt, this message translates to:
  /// **'Preparando sincronização...'**
  String get classicSyncProgressPreparing;

  /// No description provided for @classicSyncProgressCourses.
  ///
  /// In pt, this message translates to:
  /// **'Carregando turmas...'**
  String get classicSyncProgressCourses;

  /// No description provided for @classicSyncProgressGradesUnknown.
  ///
  /// In pt, this message translates to:
  /// **'Carregando notas...'**
  String get classicSyncProgressGradesUnknown;

  /// No description provided for @classicSyncProgressGrades.
  ///
  /// In pt, this message translates to:
  /// **'Carregando notas ({completed}/{total})'**
  String classicSyncProgressGrades(int completed, int total);

  /// No description provided for @classicSyncProgressSummary.
  ///
  /// In pt, this message translates to:
  /// **'Carregando resumo acadêmico...'**
  String get classicSyncProgressSummary;

  /// No description provided for @classicSyncProgressNews.
  ///
  /// In pt, this message translates to:
  /// **'Carregando notícias...'**
  String get classicSyncProgressNews;

  /// No description provided for @classicSyncProgressActivities.
  ///
  /// In pt, this message translates to:
  /// **'Carregando atividades...'**
  String get classicSyncProgressActivities;

  /// No description provided for @classicSyncProgressFinalizing.
  ///
  /// In pt, this message translates to:
  /// **'Salvando cache...'**
  String get classicSyncProgressFinalizing;

  /// No description provided for @retryButton.
  ///
  /// In pt, this message translates to:
  /// **'Tentar novamente'**
  String get retryButton;

  /// No description provided for @loadingGeneric.
  ///
  /// In pt, this message translates to:
  /// **'Carregando...'**
  String get loadingGeneric;

  /// No description provided for @navCourses.
  ///
  /// In pt, this message translates to:
  /// **'Turmas'**
  String get navCourses;

  /// No description provided for @coursesTitle.
  ///
  /// In pt, this message translates to:
  /// **'Turmas'**
  String get coursesTitle;

  /// No description provided for @coursesEmpty.
  ///
  /// In pt, this message translates to:
  /// **'Nenhuma turma encontrada.'**
  String get coursesEmpty;

  /// No description provided for @coursesUnlinked.
  ///
  /// In pt, this message translates to:
  /// **'Vincule o SIGAA para ver suas turmas.'**
  String get coursesUnlinked;

  /// No description provided for @classTabLessons.
  ///
  /// In pt, this message translates to:
  /// **'Principal'**
  String get classTabLessons;

  /// No description provided for @classTabParticipants.
  ///
  /// In pt, this message translates to:
  /// **'Participantes'**
  String get classTabParticipants;

  /// No description provided for @classTabNews.
  ///
  /// In pt, this message translates to:
  /// **'Notícias'**
  String get classTabNews;

  /// No description provided for @classTabAttendance.
  ///
  /// In pt, this message translates to:
  /// **'Frequência'**
  String get classTabAttendance;

  /// No description provided for @classTabTasks.
  ///
  /// In pt, this message translates to:
  /// **'Tarefas'**
  String get classTabTasks;

  /// No description provided for @classTabQuizzes.
  ///
  /// In pt, this message translates to:
  /// **'Questionários'**
  String get classTabQuizzes;

  /// No description provided for @participantsTeachers.
  ///
  /// In pt, this message translates to:
  /// **'Docentes'**
  String get participantsTeachers;

  /// No description provided for @participantsStudents.
  ///
  /// In pt, this message translates to:
  /// **'Discentes'**
  String get participantsStudents;

  /// No description provided for @participantsEmpty.
  ///
  /// In pt, this message translates to:
  /// **'Nenhum participante encontrado.'**
  String get participantsEmpty;

  /// No description provided for @principalEmpty.
  ///
  /// In pt, this message translates to:
  /// **'Nenhuma aula registrada neste plano.'**
  String get principalEmpty;

  /// No description provided for @lessonAttachments.
  ///
  /// In pt, this message translates to:
  /// **'Anexos'**
  String get lessonAttachments;

  /// No description provided for @attachmentOpenError.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível abrir o arquivo baixado.'**
  String get attachmentOpenError;

  /// No description provided for @attachmentDownloaded.
  ///
  /// In pt, this message translates to:
  /// **'Download concluído: {name}.'**
  String attachmentDownloaded(String name);

  /// No description provided for @openButton.
  ///
  /// In pt, this message translates to:
  /// **'Abrir'**
  String get openButton;

  /// Arquivo está em Downloads, mas faltou app para abrir o tipo
  ///
  /// In pt, this message translates to:
  /// **'Arquivo salvo na pasta Downloads, mas nenhum app do aparelho pode abrir {ext}. Instale um leitor e tente novamente.'**
  String attachmentSavedWithoutReader(String ext);

  /// Arquivo salvo na pasta Documentos exposta para Arquivos e compartilhamento
  ///
  /// In pt, this message translates to:
  /// **'Arquivo salvo nos Documentos do SPIGAA (visível em Arquivos > No Meu iPhone), mas nenhum app pode abrir {ext}. Instale um leitor e tente novamente.'**
  String attachmentSavedInDocuments(String ext);

  /// Nenhum app do aparelho sabe abrir o tipo do arquivo
  ///
  /// In pt, this message translates to:
  /// **'Nenhum app do aparelho pode abrir {ext}. Instale um leitor e tente novamente.'**
  String attachmentWithoutReader(String ext);

  /// No description provided for @attachmentFileType.
  ///
  /// In pt, this message translates to:
  /// **'este arquivo'**
  String get attachmentFileType;

  /// No description provided for @classNewsEmpty.
  ///
  /// In pt, this message translates to:
  /// **'Nenhuma notícia nesta turma.'**
  String get classNewsEmpty;

  /// No description provided for @attendanceTotalAbsences.
  ///
  /// In pt, this message translates to:
  /// **'Faltas registradas'**
  String get attendanceTotalAbsences;

  /// No description provided for @attendanceMaxAbsences.
  ///
  /// In pt, this message translates to:
  /// **'Máximo permitido'**
  String get attendanceMaxAbsences;

  /// No description provided for @attendanceRemainingAbsences.
  ///
  /// In pt, this message translates to:
  /// **'{count, plural, =1{Resta 1 falta} other{Restam {count} faltas}}'**
  String attendanceRemainingAbsences(int count);

  /// No description provided for @attendanceLimitReached.
  ///
  /// In pt, this message translates to:
  /// **'Limite de faltas atingido'**
  String get attendanceLimitReached;

  /// No description provided for @attendancePresent.
  ///
  /// In pt, this message translates to:
  /// **'Presente'**
  String get attendancePresent;

  /// No description provided for @attendanceAbsenceCount.
  ///
  /// In pt, this message translates to:
  /// **'{count, plural, =1{1 falta} other{{count} faltas}}'**
  String attendanceAbsenceCount(int count);

  /// No description provided for @attendanceUnavailable.
  ///
  /// In pt, this message translates to:
  /// **'A frequência não está disponível nesta turma.'**
  String get attendanceUnavailable;

  /// No description provided for @attendanceEmpty.
  ///
  /// In pt, this message translates to:
  /// **'Nenhuma falta registrada.'**
  String get attendanceEmpty;

  /// No description provided for @attendanceTitle.
  ///
  /// In pt, this message translates to:
  /// **'Frequência'**
  String get attendanceTitle;

  /// No description provided for @attendanceUnlinked.
  ///
  /// In pt, this message translates to:
  /// **'Vincule o SIGAA para ver sua frequência.'**
  String get attendanceUnlinked;

  /// No description provided for @attendanceLoadingTitle.
  ///
  /// In pt, this message translates to:
  /// **'Carregando frequência'**
  String get attendanceLoadingTitle;

  /// No description provided for @attendanceLoadingSubject.
  ///
  /// In pt, this message translates to:
  /// **'Carregando frequência de {subject} ({current} de {total})'**
  String attendanceLoadingSubject(String subject, int current, int total);

  /// No description provided for @attendanceLoadingCount.
  ///
  /// In pt, this message translates to:
  /// **'Turmas carregadas: {completed} de {total}'**
  String attendanceLoadingCount(int completed, int total);

  /// No description provided for @attendanceSubjectLoadFailed.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível carregar a frequência desta turma.'**
  String get attendanceSubjectLoadFailed;

  /// No description provided for @activitiesCardTitle.
  ///
  /// In pt, this message translates to:
  /// **'Minhas atividades'**
  String get activitiesCardTitle;

  /// No description provided for @activitiesEmpty.
  ///
  /// In pt, this message translates to:
  /// **'Nenhuma atividade registrada.'**
  String get activitiesEmpty;

  /// No description provided for @activitiesUnlinked.
  ///
  /// In pt, this message translates to:
  /// **'Vincule o SIGAA para ver suas atividades.'**
  String get activitiesUnlinked;

  /// No description provided for @tasksEmpty.
  ///
  /// In pt, this message translates to:
  /// **'Nenhuma tarefa nesta turma.'**
  String get tasksEmpty;

  /// No description provided for @taskYourSubmission.
  ///
  /// In pt, this message translates to:
  /// **'Sua entrega'**
  String get taskYourSubmission;

  /// No description provided for @taskNoSubmissionContent.
  ///
  /// In pt, this message translates to:
  /// **'O SIGAA não forneceu detalhes da entrega.'**
  String get taskNoSubmissionContent;

  /// No description provided for @taskSubmissionComments.
  ///
  /// In pt, this message translates to:
  /// **'Seus comentários'**
  String get taskSubmissionComments;

  /// No description provided for @taskCorrection.
  ///
  /// In pt, this message translates to:
  /// **'Correção'**
  String get taskCorrection;

  /// No description provided for @taskNoCorrection.
  ///
  /// In pt, this message translates to:
  /// **'Esta entrega ainda não foi corrigida.'**
  String get taskNoCorrection;

  /// No description provided for @taskGrade.
  ///
  /// In pt, this message translates to:
  /// **'Nota: {grade}'**
  String taskGrade(String grade);

  /// No description provided for @taskTeacherComments.
  ///
  /// In pt, this message translates to:
  /// **'Comentários do professor'**
  String get taskTeacherComments;

  /// No description provided for @taskDownloadFile.
  ///
  /// In pt, this message translates to:
  /// **'Baixar arquivo'**
  String get taskDownloadFile;

  /// No description provided for @taskDeliveryTitle.
  ///
  /// In pt, this message translates to:
  /// **'Preparar entrega da tarefa'**
  String get taskDeliveryTitle;

  /// No description provided for @taskChooseFile.
  ///
  /// In pt, this message translates to:
  /// **'Anexo'**
  String get taskChooseFile;

  /// No description provided for @taskSelectAttachment.
  ///
  /// In pt, this message translates to:
  /// **'Anexar foto ou arquivo'**
  String get taskSelectAttachment;

  /// No description provided for @taskReplaceAttachment.
  ///
  /// In pt, this message translates to:
  /// **'Alterar anexo'**
  String get taskReplaceAttachment;

  /// No description provided for @taskCommentsVisibleToTeacher.
  ///
  /// In pt, this message translates to:
  /// **'Comentários que podem ser visualizados pelo professor:'**
  String get taskCommentsVisibleToTeacher;

  /// No description provided for @taskLocalOnlyNotice.
  ///
  /// In pt, this message translates to:
  /// **'Escolha uma foto ou arquivo de até 10 MB.'**
  String get taskLocalOnlyNotice;

  /// No description provided for @taskSelectFile.
  ///
  /// In pt, this message translates to:
  /// **'Escolher arquivo'**
  String get taskSelectFile;

  /// No description provided for @taskSelectPhoto.
  ///
  /// In pt, this message translates to:
  /// **'Escolher foto ou vídeo'**
  String get taskSelectPhoto;

  /// No description provided for @taskReplacePhoto.
  ///
  /// In pt, this message translates to:
  /// **'Escolher outra foto'**
  String get taskReplacePhoto;

  /// No description provided for @taskOpeningPicker.
  ///
  /// In pt, this message translates to:
  /// **'Abrindo seletor de arquivos…'**
  String get taskOpeningPicker;

  /// No description provided for @taskRemoveFile.
  ///
  /// In pt, this message translates to:
  /// **'Remover arquivo selecionado'**
  String get taskRemoveFile;

  /// No description provided for @taskReplaceFile.
  ///
  /// In pt, this message translates to:
  /// **'Escolher outro arquivo'**
  String get taskReplaceFile;

  /// No description provided for @taskSubmit.
  ///
  /// In pt, this message translates to:
  /// **'Enviar tarefa'**
  String get taskSubmit;

  /// No description provided for @taskSubmitting.
  ///
  /// In pt, this message translates to:
  /// **'Enviando…'**
  String get taskSubmitting;

  /// No description provided for @taskSubmitReadyNotice.
  ///
  /// In pt, this message translates to:
  /// **'O arquivo e os comentários selecionados serão enviados ao professor.'**
  String get taskSubmitReadyNotice;

  /// No description provided for @taskSubmitSuccess.
  ///
  /// In pt, this message translates to:
  /// **'Tarefa enviada com sucesso.'**
  String get taskSubmitSuccess;

  /// No description provided for @taskSubmitError.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível confirmar o envio. Confira no SIGAA antes de tentar novamente.'**
  String get taskSubmitError;

  /// No description provided for @taskFilePickerError.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível abrir o seletor de arquivos. Tente novamente.'**
  String get taskFilePickerError;

  /// No description provided for @taskFileTooLarge.
  ///
  /// In pt, this message translates to:
  /// **'Este arquivo ultrapassa o limite de 10 MB. Escolha um arquivo menor.'**
  String get taskFileTooLarge;

  /// No description provided for @quizzesEmpty.
  ///
  /// In pt, this message translates to:
  /// **'Nenhum questionário nesta turma.'**
  String get quizzesEmpty;

  /// No description provided for @quizStartAttempt.
  ///
  /// In pt, this message translates to:
  /// **'Iniciar tentativa'**
  String get quizStartAttempt;

  /// No description provided for @quizResumeAttempt.
  ///
  /// In pt, this message translates to:
  /// **'Continuar tentativa'**
  String get quizResumeAttempt;

  /// No description provided for @quizViewResult.
  ///
  /// In pt, this message translates to:
  /// **'Ver resposta submetida'**
  String get quizViewResult;

  /// No description provided for @quizActiveAttempt.
  ///
  /// In pt, this message translates to:
  /// **'Você iniciou esta tentativa, mas ainda não a enviou. É possível continuá-la enquanto houver tempo.'**
  String get quizActiveAttempt;

  /// No description provided for @quizInstructions.
  ///
  /// In pt, this message translates to:
  /// **'Instruções'**
  String get quizInstructions;

  /// No description provided for @quizDisclosureTitle.
  ///
  /// In pt, this message translates to:
  /// **'Antes de começar'**
  String get quizDisclosureTitle;

  /// No description provided for @quizDisclosureBody.
  ///
  /// In pt, this message translates to:
  /// **'Ao iniciar o questionário, uma tentativa é contabilizada no SIGAA imediatamente. Se a conexão cair, você poderá continuar a mesma tentativa enquanto houver tempo.\n\nO aplicativo não se responsabiliza por falhas, respostas incorretas, tentativas perdidas ou qualquer outro problema decorrente de responder ou enviar o questionário pelo aplicativo. Ao continuar, você declara estar ciente e aceita esse risco.'**
  String get quizDisclosureBody;

  /// No description provided for @quizDisclosureAccept.
  ///
  /// In pt, this message translates to:
  /// **'Entendo e aceito'**
  String get quizDisclosureAccept;

  /// No description provided for @quizCancel.
  ///
  /// In pt, this message translates to:
  /// **'Cancelar'**
  String get quizCancel;

  /// No description provided for @quizQuestionProgress.
  ///
  /// In pt, this message translates to:
  /// **'{answered} de {total} respondidas'**
  String quizQuestionProgress(int answered, int total);

  /// No description provided for @quizUnsupportedQuestion.
  ///
  /// In pt, this message translates to:
  /// **'Este tipo de questão não pode ser respondido pelo aplicativo.'**
  String get quizUnsupportedQuestion;

  /// No description provided for @quizAnswerTextHint.
  ///
  /// In pt, this message translates to:
  /// **'Digite sua resposta'**
  String get quizAnswerTextHint;

  /// No description provided for @quizAnswerRequired.
  ///
  /// In pt, this message translates to:
  /// **'Responda todas as questões antes de enviar.'**
  String get quizAnswerRequired;

  /// No description provided for @quizSubmitBlockedUnsupported.
  ///
  /// In pt, this message translates to:
  /// **'O envio está desativado porque o questionário tem um tipo de questão que o aplicativo não consegue responder.'**
  String get quizSubmitBlockedUnsupported;

  /// No description provided for @quizSubmit.
  ///
  /// In pt, this message translates to:
  /// **'Enviar respostas'**
  String get quizSubmit;

  /// No description provided for @quizSubmitting.
  ///
  /// In pt, this message translates to:
  /// **'Enviando…'**
  String get quizSubmitting;

  /// No description provided for @quizConfirmTitle.
  ///
  /// In pt, this message translates to:
  /// **'Enviar questionário?'**
  String get quizConfirmTitle;

  /// No description provided for @quizConfirmBody.
  ///
  /// In pt, this message translates to:
  /// **'Você respondeu {answered} de {total} questões. O envio é definitivo e consome esta tentativa. Continuar?'**
  String quizConfirmBody(int answered, int total);

  /// No description provided for @quizConfirmSend.
  ///
  /// In pt, this message translates to:
  /// **'Enviar'**
  String get quizConfirmSend;

  /// No description provided for @quizSubmitError.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível confirmar o envio. Confira no SIGAA antes de tentar novamente.'**
  String get quizSubmitError;

  /// No description provided for @quizSentNotice.
  ///
  /// In pt, this message translates to:
  /// **'O SIGAA aceitou o envio.'**
  String get quizSentNotice;

  /// No description provided for @quizResultTitle.
  ///
  /// In pt, this message translates to:
  /// **'Resultado enviado'**
  String get quizResultTitle;

  /// No description provided for @quizResultEmpty.
  ///
  /// In pt, this message translates to:
  /// **'O SIGAA não forneceu um resumo do resultado.'**
  String get quizResultEmpty;

  /// No description provided for @quizResultScore.
  ///
  /// In pt, this message translates to:
  /// **'Acerto'**
  String get quizResultScore;

  /// No description provided for @quizResultFeedback.
  ///
  /// In pt, this message translates to:
  /// **'Feedback geral'**
  String get quizResultFeedback;

  /// No description provided for @quizResultSentAt.
  ///
  /// In pt, this message translates to:
  /// **'Horário de envio'**
  String get quizResultSentAt;

  /// No description provided for @quizLoadIntro.
  ///
  /// In pt, this message translates to:
  /// **'Abrindo questionário…'**
  String get quizLoadIntro;

  /// No description provided for @quizLoadAttempt.
  ///
  /// In pt, this message translates to:
  /// **'Abrindo tentativa…'**
  String get quizLoadAttempt;

  /// No description provided for @quizAttemptTimerMissing.
  ///
  /// In pt, this message translates to:
  /// **'O SIGAA não informou o tempo restante.'**
  String get quizAttemptTimerMissing;

  /// No description provided for @statusDelivered.
  ///
  /// In pt, this message translates to:
  /// **'Entregue'**
  String get statusDelivered;

  /// No description provided for @statusPending.
  ///
  /// In pt, this message translates to:
  /// **'Pendente'**
  String get statusPending;

  /// No description provided for @statusAnswered.
  ///
  /// In pt, this message translates to:
  /// **'Respondido'**
  String get statusAnswered;

  /// No description provided for @statusAvailable.
  ///
  /// In pt, this message translates to:
  /// **'Disponível'**
  String get statusAvailable;

  /// No description provided for @statusScheduled.
  ///
  /// In pt, this message translates to:
  /// **'Agendado'**
  String get statusScheduled;

  /// No description provided for @statusUnavailable.
  ///
  /// In pt, this message translates to:
  /// **'Indisponível'**
  String get statusUnavailable;

  /// No description provided for @newsCardTitle.
  ///
  /// In pt, this message translates to:
  /// **'Notícias'**
  String get newsCardTitle;

  /// No description provided for @newsSeeAll.
  ///
  /// In pt, this message translates to:
  /// **'Ver todas'**
  String get newsSeeAll;

  /// No description provided for @newsUnlinked.
  ///
  /// In pt, this message translates to:
  /// **'Vincule o SIGAA para ver as notícias.'**
  String get newsUnlinked;

  /// No description provided for @newsEmpty.
  ///
  /// In pt, this message translates to:
  /// **'Nenhuma notícia disponível.'**
  String get newsEmpty;

  /// No description provided for @newsCoordination.
  ///
  /// In pt, this message translates to:
  /// **'Coordenação'**
  String get newsCoordination;

  /// No description provided for @newsOpenLink.
  ///
  /// In pt, this message translates to:
  /// **'Abrir link'**
  String get newsOpenLink;

  /// No description provided for @newsLinkError.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível abrir o link.'**
  String get newsLinkError;

  /// No description provided for @widgetTitle.
  ///
  /// In pt, this message translates to:
  /// **'Aulas de hoje'**
  String get widgetTitle;

  /// No description provided for @widgetLoginPrompt.
  ///
  /// In pt, this message translates to:
  /// **'Faça login no app.'**
  String get widgetLoginPrompt;

  /// No description provided for @widgetEmptyToday.
  ///
  /// In pt, this message translates to:
  /// **'Nenhuma aula hoje.'**
  String get widgetEmptyToday;

  /// No description provided for @widgetUpdatedPrefix.
  ///
  /// In pt, this message translates to:
  /// **'Atualizado'**
  String get widgetUpdatedPrefix;

  /// No description provided for @updateTitle.
  ///
  /// In pt, this message translates to:
  /// **'Atualizações'**
  String get updateTitle;

  /// No description provided for @updateCurrentVersion.
  ///
  /// In pt, this message translates to:
  /// **'Versão atual: {version} ({build})'**
  String updateCurrentVersion(Object build, Object version);

  /// No description provided for @updateCurrentVersionUnknown.
  ///
  /// In pt, this message translates to:
  /// **'Versão atual indisponível'**
  String get updateCurrentVersionUnknown;

  /// No description provided for @updateCheckButton.
  ///
  /// In pt, this message translates to:
  /// **'Verificar atualizações'**
  String get updateCheckButton;

  /// No description provided for @updateChecking.
  ///
  /// In pt, this message translates to:
  /// **'Verificando atualizações…'**
  String get updateChecking;

  /// No description provided for @updateUpToDate.
  ///
  /// In pt, this message translates to:
  /// **'O SPIGAA está atualizado.'**
  String get updateUpToDate;

  /// No description provided for @updateAvailableVersion.
  ///
  /// In pt, this message translates to:
  /// **'Atualização disponível: {version}'**
  String updateAvailableVersion(Object version);

  /// No description provided for @updateAvailableTitle.
  ///
  /// In pt, this message translates to:
  /// **'Atualização disponível'**
  String get updateAvailableTitle;

  /// No description provided for @updateAvailableBody.
  ///
  /// In pt, this message translates to:
  /// **'A versão {version} (build {build}) está disponível.'**
  String updateAvailableBody(Object build, Object version);

  /// No description provided for @updateDownloadSize.
  ///
  /// In pt, this message translates to:
  /// **'Tamanho do download: {size}'**
  String updateDownloadSize(Object size);

  /// No description provided for @updateReleaseNotes.
  ///
  /// In pt, this message translates to:
  /// **'Novidades'**
  String get updateReleaseNotes;

  /// No description provided for @updateDownloadButton.
  ///
  /// In pt, this message translates to:
  /// **'Baixar e instalar'**
  String get updateDownloadButton;

  /// No description provided for @updateDownloading.
  ///
  /// In pt, this message translates to:
  /// **'Baixando atualização…'**
  String get updateDownloading;

  /// No description provided for @updateDownloadProgress.
  ///
  /// In pt, this message translates to:
  /// **'Baixando: {percent}%'**
  String updateDownloadProgress(Object percent);

  /// No description provided for @updateInstallButton.
  ///
  /// In pt, this message translates to:
  /// **'Instalar'**
  String get updateInstallButton;

  /// No description provided for @updateInstallReady.
  ///
  /// In pt, this message translates to:
  /// **'Download concluído. Pronto para instalar.'**
  String get updateInstallReady;

  /// No description provided for @updateInstalling.
  ///
  /// In pt, this message translates to:
  /// **'Abrindo o instalador do Android…'**
  String get updateInstalling;

  /// No description provided for @updateLater.
  ///
  /// In pt, this message translates to:
  /// **'Depois'**
  String get updateLater;

  /// No description provided for @updateSkipVersion.
  ///
  /// In pt, this message translates to:
  /// **'Pular esta versão'**
  String get updateSkipVersion;

  /// No description provided for @updateReviewButton.
  ///
  /// In pt, this message translates to:
  /// **'Ver atualização'**
  String get updateReviewButton;

  /// No description provided for @updateOpenSettings.
  ///
  /// In pt, this message translates to:
  /// **'Abrir configurações'**
  String get updateOpenSettings;

  /// No description provided for @updatePermissionRequired.
  ///
  /// In pt, this message translates to:
  /// **'Permita a instalação de apps desta fonte para continuar.'**
  String get updatePermissionRequired;

  /// No description provided for @updatePermissionDenied.
  ///
  /// In pt, this message translates to:
  /// **'A permissão não foi concedida. Permita a instalação de apps desta fonte e tente novamente.'**
  String get updatePermissionDenied;

  /// No description provided for @updatePermissionSettingsFailed.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível abrir as configurações do Android. Permita instalações para este app nas configurações do sistema e tente novamente.'**
  String get updatePermissionSettingsFailed;

  /// No description provided for @updateErrorNetwork.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível verificar atualizações. Verifique sua conexão.'**
  String get updateErrorNetwork;

  /// No description provided for @updateErrorInvalid.
  ///
  /// In pt, this message translates to:
  /// **'O manifesto de atualização é inválido.'**
  String get updateErrorInvalid;

  /// No description provided for @updateErrorChecksum.
  ///
  /// In pt, this message translates to:
  /// **'O download falhou na verificação de integridade.'**
  String get updateErrorChecksum;

  /// No description provided for @updateErrorStorage.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível salvar a atualização.'**
  String get updateErrorStorage;

  /// No description provided for @updateErrorInstall.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível iniciar a instalação.'**
  String get updateErrorInstall;

  /// No description provided for @updateErrorGeneric.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível verificar atualizações.'**
  String get updateErrorGeneric;

  /// No description provided for @updateInstallNowButton.
  ///
  /// In pt, this message translates to:
  /// **'Instalar agora'**
  String get updateInstallNowButton;

  /// No description provided for @gradesDiagnosticExportTooltip.
  ///
  /// In pt, this message translates to:
  /// **'Exportar diagnóstico das notas'**
  String get gradesDiagnosticExportTooltip;

  /// No description provided for @gradesDiagnosticExportSaved.
  ///
  /// In pt, this message translates to:
  /// **'Diagnóstico salvo em {path}'**
  String gradesDiagnosticExportSaved(String path);

  /// No description provided for @gradesDiagnosticExportFailed.
  ///
  /// In pt, this message translates to:
  /// **'Não foi possível exportar o diagnóstico.'**
  String get gradesDiagnosticExportFailed;
}

class _AppLocalizationsDelegate extends LocalizationsDelegate<AppLocalizations> {
  const _AppLocalizationsDelegate();

  @override
  Future<AppLocalizations> load(Locale locale) {
    return SynchronousFuture<AppLocalizations>(lookupAppLocalizations(locale));
  }

  @override
  bool isSupported(Locale locale) => <String>['en', 'pt'].contains(locale.languageCode);

  @override
  bool shouldReload(_AppLocalizationsDelegate old) => false;
}

AppLocalizations lookupAppLocalizations(Locale locale) {
  // Lookup logic when only language code is specified.
  switch (locale.languageCode) {
    case 'en':
      return AppLocalizationsEn();
    case 'pt':
      return AppLocalizationsPt();
  }

  throw FlutterError(
    'AppLocalizations.delegate failed to load unsupported locale "$locale". This is likely '
    'an issue with the localizations generation tool. Please file an issue '
    'on GitHub with a reproducible sample app and the gen-l10n configuration '
    'that was used.',
  );
}
