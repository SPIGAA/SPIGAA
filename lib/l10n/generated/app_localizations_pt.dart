// ignore_for_file: deprecated_member_use

// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Portuguese (`pt`).
class AppLocalizationsPt extends AppLocalizations {
  AppLocalizationsPt([String locale = 'pt']) : super(locale);

  @override
  String get appTitle => 'Portal do Estudante';

  @override
  String get loginTagline => 'A revolução começa aqui';

  @override
  String get loginSubtitle => 'Use seu usuário e senha do SIGAA';

  @override
  String get loginUsernameLabel => 'Usuário';

  @override
  String get loginUsernameRequired => 'Digite seu usuário';

  @override
  String get loginPasswordLabel => 'Senha';

  @override
  String get loginPasswordRequired => 'Digite sua senha';

  @override
  String get loginShowPassword => 'Mostrar senha';

  @override
  String get loginHidePassword => 'Ocultar senha';

  @override
  String get loginButton => 'Entrar';

  @override
  String get loginConnecting => 'Entrando na sua conta...';

  @override
  String get restoreLoading => 'Restaurando sua sessão...';

  @override
  String get restoreFailureTitle => 'Não foi possível restaurar sua sessão';

  @override
  String get restoreFailureMessage =>
      'Sua sessão salva continua disponível, mas não foi possível carregar seus dados. Verifique sua conexão e tente novamente.';

  @override
  String get restoreViewCachedData => 'Ver dados salvos';

  @override
  String get restoreSignInButton => 'Ir para o login';

  @override
  String get loginFailedTitle => 'Não foi possível entrar';

  @override
  String get widgetCleanupFailedTitle => 'Não foi possível limpar os widgets';

  @override
  String get widgetCleanupFailedMessage =>
      'Você saiu da conta, mas os widgets ainda podem mostrar dados antigos. Tente limpar novamente.';

  @override
  String get credentialCleanupFailedTitle => 'Não foi possível remover as credenciais do SIGAA';

  @override
  String get credentialCleanupFailedMessage =>
      'O app não conseguiu excluir o usuário e a senha do SIGAA do armazenamento seguro. Tente novamente antes de entrar em um dispositivo compartilhado.';

  @override
  String loginSuccess(String name) {
    return 'Bem-vindo, $name!';
  }

  @override
  String get detailsShow => 'Mais detalhes';

  @override
  String get detailsHide => 'Ocultar detalhes';

  @override
  String get detailsLogcat => 'Se precisar relatar um problema, envie esta mensagem.';

  @override
  String get authNetwork => 'Sem conexão com a internet. Verifique sua rede e tente novamente.';

  @override
  String get authUnreachable =>
      'Não foi possível conectar ao servidor. Verifique sua rede e tente novamente.';

  @override
  String get authTimeout => 'O servidor demorou para responder. Tente novamente em instantes.';

  @override
  String get authTls => 'Não foi possível abrir uma conexão segura. Tente novamente.';

  @override
  String get authBadCredentials => 'Usuário ou senha incorretos. Confira e tente novamente.';

  @override
  String get authSession => 'Não conseguimos iniciar sua sessão. Tente novamente.';

  @override
  String get authOauth => 'O acesso não foi autorizado. Tente novamente.';

  @override
  String get authServer => 'O servidor teve um problema. Tente novamente mais tarde.';

  @override
  String get authApi => 'O serviço de dados teve um problema. Tente novamente mais tarde.';

  @override
  String get authSessionExpired => 'Sua sessão terminou. Entre novamente.';

  @override
  String get authUnknown => 'Algo deu errado. Tente novamente.';

  @override
  String get navHome => 'Início';

  @override
  String get navSchedule => 'Horários';

  @override
  String get navGrades => 'Notas';

  @override
  String get navAttendance => 'Frequência';

  @override
  String get overviewTitle => 'Início';

  @override
  String overviewGreeting(String firstName) {
    return 'Olá, $firstName';
  }

  @override
  String get academicSummaryTitle => 'Resumo acadêmico';

  @override
  String get academicIndicesTitle => 'Índices Acadêmicos';

  @override
  String get integralizationsTitle => 'Integralizações';

  @override
  String integralizationComplete(String percent) {
    return '$percent% integralizado';
  }

  @override
  String get integralizationPendingRequired => 'CH obrigatória pendente';

  @override
  String get integralizationPendingElective => 'CH optativa pendente';

  @override
  String get integralizationTotalHours => 'CH total do currículo';

  @override
  String get profileTooltip => 'Perfil';

  @override
  String get todayClasses => 'Aulas de hoje';

  @override
  String get overviewEmptyToday => 'Nenhuma aula hoje.';

  @override
  String get labelEnrollment => 'Matrícula';

  @override
  String get labelCourse => 'Curso';

  @override
  String get labelPeriod => 'Período';

  @override
  String get labelUser => 'Usuário';

  @override
  String get scheduleTitle => 'Horários';

  @override
  String get scheduleEmpty => 'Nenhuma aula neste dia.';

  @override
  String get gradesTitle => 'Notas';

  @override
  String get gradesEmpty => 'Nenhuma nota disponível.';

  @override
  String get gradesUnlinked => 'Vincule o SIGAA para carregar suas notas.';

  @override
  String get gradesLoadingTitle => 'Carregando notas';

  @override
  String gradesLoadingSubject(String subject, int current, int total) {
    return 'Carregando notas de $subject ($current de $total)';
  }

  @override
  String gradesLoadingCount(int completed, int total) {
    return 'Disciplinas carregadas: $completed de $total';
  }

  @override
  String get periodAverageTitle => 'Média do período';

  @override
  String get periodNoGrades => 'Nenhuma nota lançada até o momento.';

  @override
  String periodAverageOf(int graded, int total) {
    return 'Média de $graded de $total disciplinas com nota';
  }

  @override
  String gradesComputedSubjects(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count disciplinas calculadas',
      one: '1 disciplina calculada',
    );
    return '$_temp0';
  }

  @override
  String get periodSimpleMeanNote =>
      'SIGAA não informa carga horária por disciplina, então a média é simples (disciplinas com peso igual).';

  @override
  String get subjectNoGrades => 'Sem notas lançadas.';

  @override
  String unitGradeLabel(int index, String grade) {
    return 'Unidade $index — $grade';
  }

  @override
  String recoveryGradeLabel(String grade) {
    return 'Recuperação — $grade';
  }

  @override
  String gradesEvalWeight(String abbr, String weight) {
    return '$abbr • peso $weight';
  }

  @override
  String computedUnitGrade(String value) {
    return 'Média calculada: $value (Σ nota×peso ÷ Σ peso)';
  }

  @override
  String gradesBadgePartial(int graded, int total) {
    return 'parcial ($graded/$total)';
  }

  @override
  String get gradesBadgeComputed => 'calculada';

  @override
  String get gradesBadgeProvisional => 'Provisória · API';

  @override
  String get gradesProvisionalUnverified => 'Não confirmada pelo SIGAA';

  @override
  String get gradesPeriodProvisional => 'inclui notas provisórias (API)';

  @override
  String get gradesOutOfTen => '/10';

  @override
  String get profileTitle => 'Perfil';

  @override
  String get licensesButton => 'Licenças de código aberto';

  @override
  String get serviceHealthTitle => 'Status dos serviços';

  @override
  String get serviceHealthOverall => 'Visão geral';

  @override
  String get serviceHealthRestApi => 'API Meu IFSC';

  @override
  String get serviceHealthSigaa => 'SIGAA';

  @override
  String get serviceHealthBackend => 'Servidor';

  @override
  String get serviceHealthLevelUnknown => 'Não verificado';

  @override
  String get serviceHealthLevelHealthy => 'Operacional';

  @override
  String get serviceHealthLevelDegraded => 'Com instabilidade';

  @override
  String get serviceHealthLevelUnavailable => 'Indisponível';

  @override
  String serviceHealthLastChecked(String time) {
    return 'Última verificação: $time';
  }

  @override
  String get serviceHealthCheckBackend => 'Verificar servidor';

  @override
  String get serviceHealthOutcomeSuccess => 'Resposta recebida';

  @override
  String get serviceHealthOutcomeExpectedEmpty => 'Sem resultados (normal)';

  @override
  String get serviceHealthOutcomeAuthentication => 'Sessão expirada (401)';

  @override
  String get serviceHealthOutcomeAuthorization => 'Acesso negado (403)';

  @override
  String get serviceHealthOutcomeTimeout => 'Tempo esgotado';

  @override
  String get serviceHealthOutcomeConnection => 'Falha de conexão';

  @override
  String get serviceHealthOutcomeServerError => 'Erro do servidor (5xx)';

  @override
  String get serviceHealthOutcomeParseError => 'Resposta inválida';

  @override
  String get serviceHealthOutcomeValidation => 'Validação do app';

  @override
  String get serviceHealthOutcomeClientError => 'Pedido recusado';

  @override
  String get serviceHealthOutcomeServiceDown => 'Serviço fora do ar';

  @override
  String get serviceHealthOutcomeUnknown => 'Falha desconhecida';

  @override
  String get appearanceTitle => 'Aparência';

  @override
  String get languageTitle => 'Idioma';

  @override
  String get languageSystem => 'Sistema';

  @override
  String get languagePortuguese => 'Português';

  @override
  String get languageEnglish => 'English';

  @override
  String get themeSystem => 'Sistema';

  @override
  String get themeLight => 'Claro';

  @override
  String get themeDark => 'Escuro';

  @override
  String get themeColorTitle => 'Cor do app';

  @override
  String get themeColorGreen => 'Verde';

  @override
  String get themeColorBlue => 'Azul';

  @override
  String get themeColorPurple => 'Roxo';

  @override
  String get themeColorOrange => 'Laranja';

  @override
  String get themeColorRed => 'Vermelho';

  @override
  String get themeColorTeal => 'Verde-azulado';

  @override
  String get themeColorPink => 'Rosa';

  @override
  String get themeColorIndigo => 'Índigo';

  @override
  String get logoutButton => 'Sair';

  @override
  String get logoutDialogTitle => 'Sair da conta?';

  @override
  String get logoutDialogMessage => 'Você precisará entrar novamente.';

  @override
  String get dialogCancel => 'Cancelar';

  @override
  String get classicCardTitle => 'SIGAA';

  @override
  String get classicCardDescription =>
      'Vincula o app ao SIGAA com suas credenciais salvas. As notas e outros recursos precisam desse vínculo.';

  @override
  String get classicLinkButton => 'Vincular';

  @override
  String get classicLinkedBadge => 'Vinculado';

  @override
  String get classicScreenTitle => 'SIGAA';

  @override
  String get classicStatusOpening => 'Abrindo o SIGAA...';

  @override
  String get classicStatusWaiting => 'Aguardando a verificação de segurança...';

  @override
  String get classicRelinkProgress => 'Reconectando ao SIGAA...';

  @override
  String get classicRelinkFailed =>
      'Não foi possível reconectar automaticamente. Você pode tentar novamente manualmente.';

  @override
  String get classicManualHint =>
      'Se pedir uma ação, toque no botão Entrar na página para continuar.';

  @override
  String get classicMissingCredentials =>
      'Suas credenciais não estão salvas. Saia da conta e entre novamente para vincular.';

  @override
  String get classicError => 'Não foi possível abrir o SIGAA. Tente novamente.';

  @override
  String get classicRelinkNeeded => 'A sessão do SIGAA expirou. Vincule novamente.';

  @override
  String get classicFetchError => 'Não foi possível carregar do SIGAA. Tente novamente.';

  @override
  String get classicCacheTitle => 'Cache local (SIGAA)';

  @override
  String get classicCacheDescription =>
      'Dados acadêmicos salvos do SIGAA para acesso offline e sincronização em segundo plano.';

  @override
  String get classicCacheStatusIdle => 'Nenhum cache';

  @override
  String get classicCacheStatusRefreshing => 'Atualizando...';

  @override
  String get classicCacheStatusSuccess => 'Atualizado';

  @override
  String get classicCacheStatusPartial => 'Parcial';

  @override
  String get classicCacheStatusFailed => 'Falhou';

  @override
  String get classicCacheStatusAuthRequired => 'Requer login no SIGAA';

  @override
  String get classicCacheStatusStale => 'Desatualizado';

  @override
  String get classicCacheStatusFresh => 'Atual';

  @override
  String classicCacheLastSync(Object time) {
    return 'Última sincronização: $time';
  }

  @override
  String get classicCacheNeverSynced => 'Nunca sincronizado';

  @override
  String get classicCacheRefreshButton => 'Atualizar agora';

  @override
  String classicCacheChangesDetected(Object count) {
    return '$count mudança(s) detectada(s)';
  }

  @override
  String get classicCacheClearButton => 'Limpar cache';

  @override
  String get backgroundExecutionTitle => 'A sincronização em segundo plano pode atrasar';

  @override
  String get backgroundExecutionDescription =>
      'A otimização de bateria do Android pode adiar sincronizações do cache e atualizações de widgets. Permitir que o SPIGAA seja executado em segundo plano é opcional e pode reduzir atrasos; a sincronização horária continua funcionando se você recusar, mas o Android pode executá-la com menos frequência.';

  @override
  String get backgroundExecutionAllow => 'Permitir atividade em segundo plano';

  @override
  String get backgroundExecutionAllowedTitle => 'Atividade em segundo plano permitida';

  @override
  String get classicCacheBackgroundNotificationTitle => 'Atualizando o cache do SIGAA';

  @override
  String get classicCacheBackgroundNotificationText =>
      'Sincronizando seus dados acadêmicos em segundo plano.';

  @override
  String get classicCacheBackgroundNotificationChannelName => 'Sincronização do cache do SIGAA';

  @override
  String get classicSyncProgressPreparing => 'Preparando sincronização...';

  @override
  String get classicSyncProgressCourses => 'Carregando turmas...';

  @override
  String get classicSyncProgressGradesUnknown => 'Carregando notas...';

  @override
  String classicSyncProgressGrades(int completed, int total) {
    return 'Carregando notas ($completed/$total)';
  }

  @override
  String get classicSyncProgressSummary => 'Carregando resumo acadêmico...';

  @override
  String get classicSyncProgressNews => 'Carregando notícias...';

  @override
  String get classicSyncProgressActivities => 'Carregando atividades...';

  @override
  String get classicSyncProgressFinalizing => 'Salvando cache...';

  @override
  String get retryButton => 'Tentar novamente';

  @override
  String get loadingGeneric => 'Carregando...';

  @override
  String get navCourses => 'Turmas';

  @override
  String get coursesTitle => 'Turmas';

  @override
  String get coursesEmpty => 'Nenhuma turma encontrada.';

  @override
  String get coursesUnlinked => 'Vincule o SIGAA para ver suas turmas.';

  @override
  String get classTabLessons => 'Principal';

  @override
  String get classTabParticipants => 'Participantes';

  @override
  String get classTabNews => 'Notícias';

  @override
  String get classTabAttendance => 'Frequência';

  @override
  String get classTabTasks => 'Tarefas';

  @override
  String get classTabQuizzes => 'Questionários';

  @override
  String get participantsTeachers => 'Docentes';

  @override
  String get participantsStudents => 'Discentes';

  @override
  String get participantsEmpty => 'Nenhum participante encontrado.';

  @override
  String get principalEmpty => 'Nenhuma aula registrada neste plano.';

  @override
  String get lessonAttachments => 'Anexos';

  @override
  String get attachmentOpenError => 'Não foi possível abrir o arquivo baixado.';

  @override
  String attachmentDownloaded(String name) {
    return 'Download concluído: $name.';
  }

  @override
  String get openButton => 'Abrir';

  @override
  String attachmentSavedWithoutReader(String ext) {
    return 'Arquivo salvo na pasta Downloads, mas nenhum app do aparelho pode abrir $ext. Instale um leitor e tente novamente.';
  }

  @override
  String attachmentSavedInDocuments(String ext) {
    return 'Arquivo salvo nos Documentos do SPIGAA (visível em Arquivos > No Meu iPhone), mas nenhum app pode abrir $ext. Instale um leitor e tente novamente.';
  }

  @override
  String attachmentWithoutReader(String ext) {
    return 'Nenhum app do aparelho pode abrir $ext. Instale um leitor e tente novamente.';
  }

  @override
  String get attachmentFileType => 'este arquivo';

  @override
  String get classNewsEmpty => 'Nenhuma notícia nesta turma.';

  @override
  String get attendanceTotalAbsences => 'Faltas registradas';

  @override
  String get attendanceMaxAbsences => 'Máximo permitido';

  @override
  String attendanceRemainingAbsences(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Restam $count faltas',
      one: 'Resta 1 falta',
    );
    return '$_temp0';
  }

  @override
  String get attendanceLimitReached => 'Limite de faltas atingido';

  @override
  String get attendancePresent => 'Presente';

  @override
  String attendanceAbsenceCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count faltas',
      one: '1 falta',
    );
    return '$_temp0';
  }

  @override
  String get attendanceUnavailable => 'A frequência não está disponível nesta turma.';

  @override
  String get attendanceEmpty => 'Nenhuma falta registrada.';

  @override
  String get attendanceTitle => 'Frequência';

  @override
  String get attendanceUnlinked => 'Vincule o SIGAA para ver sua frequência.';

  @override
  String get attendanceLoadingTitle => 'Carregando frequência';

  @override
  String attendanceLoadingSubject(String subject, int current, int total) {
    return 'Carregando frequência de $subject ($current de $total)';
  }

  @override
  String attendanceLoadingCount(int completed, int total) {
    return 'Turmas carregadas: $completed de $total';
  }

  @override
  String get attendanceSubjectLoadFailed => 'Não foi possível carregar a frequência desta turma.';

  @override
  String get activitiesCardTitle => 'Minhas atividades';

  @override
  String get activitiesEmpty => 'Nenhuma atividade registrada.';

  @override
  String get activitiesUnlinked => 'Vincule o SIGAA para ver suas atividades.';

  @override
  String get tasksEmpty => 'Nenhuma tarefa nesta turma.';

  @override
  String get taskYourSubmission => 'Sua entrega';

  @override
  String get taskNoSubmissionContent => 'O SIGAA não forneceu detalhes da entrega.';

  @override
  String get taskSubmissionComments => 'Seus comentários';

  @override
  String get taskCorrection => 'Correção';

  @override
  String get taskNoCorrection => 'Esta entrega ainda não foi corrigida.';

  @override
  String taskGrade(String grade) {
    return 'Nota: $grade';
  }

  @override
  String get taskTeacherComments => 'Comentários do professor';

  @override
  String get taskDownloadFile => 'Baixar arquivo';

  @override
  String get taskDeliveryTitle => 'Preparar entrega da tarefa';

  @override
  String get taskChooseFile => 'Anexo';

  @override
  String get taskSelectAttachment => 'Anexar foto ou arquivo';

  @override
  String get taskReplaceAttachment => 'Alterar anexo';

  @override
  String get taskCommentsVisibleToTeacher =>
      'Comentários que podem ser visualizados pelo professor:';

  @override
  String get taskLocalOnlyNotice => 'Escolha uma foto ou arquivo de até 10 MB.';

  @override
  String get taskSelectFile => 'Escolher arquivo';

  @override
  String get taskSelectPhoto => 'Escolher foto ou vídeo';

  @override
  String get taskReplacePhoto => 'Escolher outra foto';

  @override
  String get taskOpeningPicker => 'Abrindo seletor de arquivos…';

  @override
  String get taskRemoveFile => 'Remover arquivo selecionado';

  @override
  String get taskReplaceFile => 'Escolher outro arquivo';

  @override
  String get taskSubmit => 'Enviar tarefa';

  @override
  String get taskSubmitting => 'Enviando…';

  @override
  String get taskSubmitReadyNotice =>
      'O arquivo e os comentários selecionados serão enviados ao professor.';

  @override
  String get taskSubmitSuccess => 'Tarefa enviada com sucesso.';

  @override
  String get taskSubmitError =>
      'Não foi possível confirmar o envio. Confira no SIGAA antes de tentar novamente.';

  @override
  String get taskFilePickerError =>
      'Não foi possível abrir o seletor de arquivos. Tente novamente.';

  @override
  String get taskFileTooLarge =>
      'Este arquivo ultrapassa o limite de 10 MB. Escolha um arquivo menor.';

  @override
  String get quizzesEmpty => 'Nenhum questionário nesta turma.';

  @override
  String get quizStartAttempt => 'Iniciar tentativa';

  @override
  String get quizResumeAttempt => 'Continuar tentativa';

  @override
  String get quizViewResult => 'Ver resposta submetida';

  @override
  String get quizActiveAttempt =>
      'Você iniciou esta tentativa, mas ainda não a enviou. É possível continuá-la enquanto houver tempo.';

  @override
  String get quizInstructions => 'Instruções';

  @override
  String get quizDisclosureTitle => 'Antes de começar';

  @override
  String get quizDisclosureBody =>
      'Ao iniciar o questionário, uma tentativa é contabilizada no SIGAA imediatamente. Se a conexão cair, você poderá continuar a mesma tentativa enquanto houver tempo.\n\nO aplicativo não se responsabiliza por falhas, respostas incorretas, tentativas perdidas ou qualquer outro problema decorrente de responder ou enviar o questionário pelo aplicativo. Ao continuar, você declara estar ciente e aceita esse risco.';

  @override
  String get quizDisclosureAccept => 'Entendo e aceito';

  @override
  String get quizCancel => 'Cancelar';

  @override
  String quizQuestionProgress(int answered, int total) {
    return '$answered de $total respondidas';
  }

  @override
  String get quizUnsupportedQuestion =>
      'Este tipo de questão não pode ser respondido pelo aplicativo.';

  @override
  String get quizAnswerTextHint => 'Digite sua resposta';

  @override
  String get quizAnswerRequired => 'Responda todas as questões antes de enviar.';

  @override
  String get quizSubmitBlockedUnsupported =>
      'O envio está desativado porque o questionário tem um tipo de questão que o aplicativo não consegue responder.';

  @override
  String get quizSubmit => 'Enviar respostas';

  @override
  String get quizSubmitting => 'Enviando…';

  @override
  String get quizConfirmTitle => 'Enviar questionário?';

  @override
  String quizConfirmBody(int answered, int total) {
    return 'Você respondeu $answered de $total questões. O envio é definitivo e consome esta tentativa. Continuar?';
  }

  @override
  String get quizConfirmSend => 'Enviar';

  @override
  String get quizSubmitError =>
      'Não foi possível confirmar o envio. Confira no SIGAA antes de tentar novamente.';

  @override
  String get quizSentNotice => 'O SIGAA aceitou o envio.';

  @override
  String get quizResultTitle => 'Resultado enviado';

  @override
  String get quizResultEmpty => 'O SIGAA não forneceu um resumo do resultado.';

  @override
  String get quizResultScore => 'Acerto';

  @override
  String get quizResultFeedback => 'Feedback geral';

  @override
  String get quizResultSentAt => 'Horário de envio';

  @override
  String get quizLoadIntro => 'Abrindo questionário…';

  @override
  String get quizLoadAttempt => 'Abrindo tentativa…';

  @override
  String get quizAttemptTimerMissing => 'O SIGAA não informou o tempo restante.';

  @override
  String get statusDelivered => 'Entregue';

  @override
  String get statusPending => 'Pendente';

  @override
  String get statusAnswered => 'Respondido';

  @override
  String get statusAvailable => 'Disponível';

  @override
  String get statusScheduled => 'Agendado';

  @override
  String get statusUnavailable => 'Indisponível';

  @override
  String get newsCardTitle => 'Notícias';

  @override
  String get newsSeeAll => 'Ver todas';

  @override
  String get newsUnlinked => 'Vincule o SIGAA para ver as notícias.';

  @override
  String get newsEmpty => 'Nenhuma notícia disponível.';

  @override
  String get newsCoordination => 'Coordenação';

  @override
  String get newsOpenLink => 'Abrir link';

  @override
  String get newsLinkError => 'Não foi possível abrir o link.';

  @override
  String get widgetTitle => 'Aulas de hoje';

  @override
  String get widgetLoginPrompt => 'Faça login no app.';

  @override
  String get widgetEmptyToday => 'Nenhuma aula hoje.';

  @override
  String get widgetUpdatedPrefix => 'Atualizado';

  @override
  String get updateTitle => 'Atualizações';

  @override
  String updateCurrentVersion(Object build, Object version) {
    return 'Versão atual: $version ($build)';
  }

  @override
  String get updateCurrentVersionUnknown => 'Versão atual indisponível';

  @override
  String get updateCheckButton => 'Verificar atualizações';

  @override
  String get updateChecking => 'Verificando atualizações…';

  @override
  String get updateUpToDate => 'O SPIGAA está atualizado.';

  @override
  String updateAvailableVersion(Object version) {
    return 'Atualização disponível: $version';
  }

  @override
  String get updateAvailableTitle => 'Atualização disponível';

  @override
  String updateAvailableBody(Object build, Object version) {
    return 'A versão $version (build $build) está disponível.';
  }

  @override
  String updateDownloadSize(Object size) {
    return 'Tamanho do download: $size';
  }

  @override
  String get updateReleaseNotes => 'Novidades';

  @override
  String get updateDownloadButton => 'Baixar e instalar';

  @override
  String get updateDownloading => 'Baixando atualização…';

  @override
  String updateDownloadProgress(Object percent) {
    return 'Baixando: $percent%';
  }

  @override
  String get updateInstallButton => 'Instalar';

  @override
  String get updateInstallReady => 'Download concluído. Pronto para instalar.';

  @override
  String get updateInstalling => 'Abrindo o instalador do Android…';

  @override
  String get updateLater => 'Depois';

  @override
  String get updateSkipVersion => 'Pular esta versão';

  @override
  String get updateReviewButton => 'Ver atualização';

  @override
  String get updateOpenSettings => 'Abrir configurações';

  @override
  String get updatePermissionRequired => 'Permita a instalação de apps desta fonte para continuar.';

  @override
  String get updatePermissionDenied =>
      'A permissão não foi concedida. Permita a instalação de apps desta fonte e tente novamente.';

  @override
  String get updatePermissionSettingsFailed =>
      'Não foi possível abrir as configurações do Android. Permita instalações para este app nas configurações do sistema e tente novamente.';

  @override
  String get updateErrorNetwork =>
      'Não foi possível verificar atualizações. Verifique sua conexão.';

  @override
  String get updateErrorInvalid => 'O manifesto de atualização é inválido.';

  @override
  String get updateErrorChecksum => 'O download falhou na verificação de integridade.';

  @override
  String get updateErrorStorage => 'Não foi possível salvar a atualização.';

  @override
  String get updateErrorInstall => 'Não foi possível iniciar a instalação.';

  @override
  String get updateErrorGeneric => 'Não foi possível verificar atualizações.';

  @override
  String get updateInstallNowButton => 'Instalar agora';

  @override
  String get gradesDiagnosticExportTooltip => 'Exportar diagnóstico das notas';

  @override
  String gradesDiagnosticExportSaved(String path) {
    return 'Diagnóstico salvo em $path';
  }

  @override
  String get gradesDiagnosticExportFailed => 'Não foi possível exportar o diagnóstico.';
}
