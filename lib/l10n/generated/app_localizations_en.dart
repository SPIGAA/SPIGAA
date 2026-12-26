// ignore_for_file: deprecated_member_use

// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appTitle => 'SPIGAA';

  @override
  String get loginTagline => 'The revolution starts here';

  @override
  String get loginSubtitle => 'Use your SIGAA username and password';

  @override
  String get loginUsernameLabel => 'Username';

  @override
  String get loginUsernameRequired => 'Type your username';

  @override
  String get loginPasswordLabel => 'Password';

  @override
  String get loginPasswordRequired => 'Type your password';

  @override
  String get loginShowPassword => 'Show password';

  @override
  String get loginHidePassword => 'Hide password';

  @override
  String get loginButton => 'Sign in';

  @override
  String get loginConnecting => 'Signing in...';

  @override
  String get restoreLoading => 'Restoring your saved session...';

  @override
  String get restoreFailureTitle => 'Couldn\'t restore your session';

  @override
  String get restoreFailureMessage =>
      'Your saved session is still available, but we couldn\'t load your data. Check your connection and try again.';

  @override
  String get restoreViewCachedData => 'View cached data';

  @override
  String get restoreSignInButton => 'Go to sign in';

  @override
  String get loginFailedTitle => 'Couldn\'t sign in';

  @override
  String get widgetCleanupFailedTitle => 'Couldn\'t clear the widgets';

  @override
  String get widgetCleanupFailedMessage =>
      'You are signed out, but widgets may still show old data. Try clearing them again.';

  @override
  String get credentialCleanupFailedTitle => 'Couldn\'t remove saved SIGAA credentials';

  @override
  String get credentialCleanupFailedMessage =>
      'The app couldn\'t delete the SIGAA username and password from secure storage. Try again before signing in on a shared device.';

  @override
  String loginSuccess(String name) {
    return 'Welcome, $name!';
  }

  @override
  String get detailsShow => 'More details';

  @override
  String get detailsHide => 'Hide details';

  @override
  String get detailsLogcat => 'If you need to report a problem, send this message.';

  @override
  String get authNetwork => 'No internet connection. Check your network and try again.';

  @override
  String get authUnreachable =>
      'Couldn\'t connect to the server. Check your network and try again.';

  @override
  String get authTimeout => 'The server took too long to respond. Try again in a moment.';

  @override
  String get authTls => 'Couldn\'t open a secure connection. Try again.';

  @override
  String get authBadCredentials => 'Wrong username or password. Check and try again.';

  @override
  String get authSession => 'We couldn\'t start your session. Try again.';

  @override
  String get authOauth => 'Access wasn\'t authorized. Try again.';

  @override
  String get authServer => 'The server had a problem. Try again later.';

  @override
  String get authApi => 'The data service had a problem. Try again later.';

  @override
  String get authSessionExpired => 'Your session ended. Please sign in again.';

  @override
  String get authUnknown => 'Something went wrong. Try again.';

  @override
  String get navHome => 'Home';

  @override
  String get navSchedule => 'Schedule';

  @override
  String get navGrades => 'Grades';

  @override
  String get navAttendance => 'Attendance';

  @override
  String get overviewTitle => 'Home';

  @override
  String overviewGreeting(String firstName) {
    return 'Hello, $firstName';
  }

  @override
  String get academicSummaryTitle => 'Academic summary';

  @override
  String get academicIndicesTitle => 'Academic indices';

  @override
  String get integralizationsTitle => 'Curriculum progress';

  @override
  String integralizationComplete(String percent) {
    return '$percent% complete';
  }

  @override
  String get integralizationPendingRequired => 'Required hours pending';

  @override
  String get integralizationPendingElective => 'Elective hours pending';

  @override
  String get integralizationTotalHours => 'Total curriculum hours';

  @override
  String get profileTooltip => 'Profile';

  @override
  String get todayClasses => 'Today\'s classes';

  @override
  String get overviewEmptyToday => 'No classes today.';

  @override
  String get labelEnrollment => 'Enrollment';

  @override
  String get labelCourse => 'Course';

  @override
  String get labelPeriod => 'Term';

  @override
  String get labelUser => 'Username';

  @override
  String get scheduleTitle => 'Schedule';

  @override
  String get scheduleEmpty => 'No classes on this day.';

  @override
  String get gradesTitle => 'Grades';

  @override
  String get gradesEmpty => 'No grades available.';

  @override
  String get gradesUnlinked => 'Link SIGAA to load your grades.';

  @override
  String get gradesLoadingTitle => 'Loading grades';

  @override
  String gradesLoadingSubject(String subject, int current, int total) {
    return 'Loading grades for $subject ($current of $total)';
  }

  @override
  String gradesLoadingCount(int completed, int total) {
    return 'Subjects loaded: $completed of $total';
  }

  @override
  String get periodAverageTitle => 'Term average';

  @override
  String get periodNoGrades => 'No grades entered yet.';

  @override
  String periodAverageOf(int graded, int total) {
    return 'Average of $graded out of $total graded subjects';
  }

  @override
  String gradesComputedSubjects(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count computed subjects',
      one: '1 computed subject',
    );
    return '$_temp0';
  }

  @override
  String get periodSimpleMeanNote =>
      'SIGAA does not report credit hours per subject, so the average is a simple mean (subjects weighted equally).';

  @override
  String get subjectNoGrades => 'No grades entered.';

  @override
  String unitGradeLabel(int index, String grade) {
    return 'Unit $index — $grade';
  }

  @override
  String recoveryGradeLabel(String grade) {
    return 'Recovery — $grade';
  }

  @override
  String gradesEvalWeight(String abbr, String weight) {
    return '$abbr • weight $weight';
  }

  @override
  String computedUnitGrade(String value) {
    return 'Computed average: $value (Σ grade×weight ÷ Σ weight)';
  }

  @override
  String gradesBadgePartial(int graded, int total) {
    return 'partial ($graded/$total)';
  }

  @override
  String get gradesBadgeComputed => 'computed';

  @override
  String get gradesBadgeProvisional => 'Provisional · API';

  @override
  String get gradesProvisionalUnverified => 'Not confirmed by SIGAA';

  @override
  String get gradesPeriodProvisional => 'includes provisional (API) grades';

  @override
  String get gradesOutOfTen => '/10';

  @override
  String get profileTitle => 'Profile';

  @override
  String get licensesButton => 'Open Source Licenses';

  @override
  String get serviceHealthTitle => 'Service status';

  @override
  String get serviceHealthOverall => 'Overall';

  @override
  String get serviceHealthRestApi => 'Meu IFSC API';

  @override
  String get serviceHealthSigaa => 'SIGAA';

  @override
  String get serviceHealthBackend => 'Backend';

  @override
  String get serviceHealthLevelUnknown => 'Not checked';

  @override
  String get serviceHealthLevelHealthy => 'Operational';

  @override
  String get serviceHealthLevelDegraded => 'Degraded';

  @override
  String get serviceHealthLevelUnavailable => 'Unavailable';

  @override
  String serviceHealthLastChecked(String time) {
    return 'Last checked: $time';
  }

  @override
  String get serviceHealthCheckBackend => 'Check backend';

  @override
  String get serviceHealthOutcomeSuccess => 'Response received';

  @override
  String get serviceHealthOutcomeExpectedEmpty => 'No results (normal)';

  @override
  String get serviceHealthOutcomeAuthentication => 'Session expired (401)';

  @override
  String get serviceHealthOutcomeAuthorization => 'Access denied (403)';

  @override
  String get serviceHealthOutcomeTimeout => 'Timed out';

  @override
  String get serviceHealthOutcomeConnection => 'Connection failed';

  @override
  String get serviceHealthOutcomeServerError => 'Server error (5xx)';

  @override
  String get serviceHealthOutcomeParseError => 'Invalid response';

  @override
  String get serviceHealthOutcomeValidation => 'App validation';

  @override
  String get serviceHealthOutcomeClientError => 'Request rejected';

  @override
  String get serviceHealthOutcomeServiceDown => 'Service down';

  @override
  String get serviceHealthOutcomeUnknown => 'Unknown failure';

  @override
  String get appearanceTitle => 'Appearance';

  @override
  String get languageTitle => 'Language';

  @override
  String get languageSystem => 'System';

  @override
  String get languagePortuguese => 'Português';

  @override
  String get languageEnglish => 'English';

  @override
  String get themeSystem => 'System';

  @override
  String get themeLight => 'Light';

  @override
  String get themeDark => 'Dark';

  @override
  String get themeColorTitle => 'App color';

  @override
  String get themeColorGreen => 'Green';

  @override
  String get themeColorBlue => 'Blue';

  @override
  String get themeColorPurple => 'Purple';

  @override
  String get themeColorOrange => 'Orange';

  @override
  String get themeColorRed => 'Red';

  @override
  String get themeColorTeal => 'Teal';

  @override
  String get themeColorPink => 'Pink';

  @override
  String get themeColorIndigo => 'Indigo';

  @override
  String get logoutButton => 'Sign out';

  @override
  String get logoutDialogTitle => 'Sign out?';

  @override
  String get logoutDialogMessage => 'You\'ll need to sign in again.';

  @override
  String get dialogCancel => 'Cancel';

  @override
  String get classicCardTitle => 'SIGAA';

  @override
  String get classicCardDescription =>
      'Links the app to SIGAA with your saved credentials. Grades and other features require this link.';

  @override
  String get classicLinkButton => 'Link';

  @override
  String get classicLinkedBadge => 'Linked';

  @override
  String get classicScreenTitle => 'SIGAA';

  @override
  String get classicStatusOpening => 'Opening SIGAA...';

  @override
  String get classicStatusWaiting => 'Waiting for the security check...';

  @override
  String get classicRelinkProgress => 'Reconnecting to SIGAA...';

  @override
  String get classicRelinkFailed =>
      'Could not reconnect automatically. You can try again manually.';

  @override
  String get classicManualHint =>
      'If it asks for an action, tap the Enter button on the page to continue.';

  @override
  String get classicMissingCredentials =>
      'Your credentials aren\'t saved. Sign out and sign in again to link.';

  @override
  String get classicError => 'Couldn\'t open SIGAA. Try again.';

  @override
  String get classicRelinkNeeded => 'The SIGAA session expired. Link again.';

  @override
  String get classicFetchError => 'Couldn\'t load from SIGAA. Try again.';

  @override
  String get classicCacheTitle => 'Local cache (SIGAA)';

  @override
  String get classicCacheDescription =>
      'Academic data saved from SIGAA for offline access and background sync.';

  @override
  String get classicCacheStatusIdle => 'No cache';

  @override
  String get classicCacheStatusRefreshing => 'Refreshing...';

  @override
  String get classicCacheStatusSuccess => 'Up to date';

  @override
  String get classicCacheStatusPartial => 'Partial';

  @override
  String get classicCacheStatusFailed => 'Failed';

  @override
  String get classicCacheStatusAuthRequired => 'SIGAA login required';

  @override
  String get classicCacheStatusStale => 'Stale';

  @override
  String get classicCacheStatusFresh => 'Fresh';

  @override
  String classicCacheLastSync(Object time) {
    return 'Last sync: $time';
  }

  @override
  String get classicCacheNeverSynced => 'Never synced';

  @override
  String get classicCacheRefreshButton => 'Refresh now';

  @override
  String classicCacheChangesDetected(Object count) {
    return '$count change(s) detected';
  }

  @override
  String get classicCacheClearButton => 'Clear cache';

  @override
  String get backgroundExecutionTitle => 'Background syncing may be delayed';

  @override
  String get backgroundExecutionDescription =>
      'Android battery optimization can postpone background cache syncs and widget updates. Allowing SPIGAA to run in the background is optional and can reduce delays; hourly sync still works if you decline, but Android may run it less often.';

  @override
  String get backgroundExecutionAllow => 'Allow background activity';

  @override
  String get backgroundExecutionAllowedTitle => 'Background activity allowed';

  @override
  String get classicCacheBackgroundNotificationTitle => 'Updating SIGAA cache';

  @override
  String get classicCacheBackgroundNotificationText =>
      'Syncing your academic data in the background.';

  @override
  String get classicCacheBackgroundNotificationChannelName => 'SIGAA cache sync';

  @override
  String get classicSyncProgressPreparing => 'Preparing sync...';

  @override
  String get classicSyncProgressCourses => 'Loading courses...';

  @override
  String get classicSyncProgressGradesUnknown => 'Loading grades...';

  @override
  String classicSyncProgressGrades(int completed, int total) {
    return 'Loading grades ($completed/$total)';
  }

  @override
  String get classicSyncProgressSummary => 'Loading academic summary...';

  @override
  String get classicSyncProgressNews => 'Loading news...';

  @override
  String get classicSyncProgressActivities => 'Loading activities...';

  @override
  String get classicSyncProgressFinalizing => 'Saving cache...';

  @override
  String get retryButton => 'Try again';

  @override
  String get loadingGeneric => 'Loading...';

  @override
  String get navCourses => 'Classes';

  @override
  String get coursesTitle => 'Classes';

  @override
  String get coursesEmpty => 'No classes found.';

  @override
  String get coursesUnlinked => 'Link SIGAA to see your classes.';

  @override
  String get classTabLessons => 'Overview';

  @override
  String get classTabParticipants => 'Participants';

  @override
  String get classTabNews => 'News';

  @override
  String get classTabAttendance => 'Attendance';

  @override
  String get classTabTasks => 'Tasks';

  @override
  String get classTabQuizzes => 'Quizzes';

  @override
  String get participantsTeachers => 'Teachers';

  @override
  String get participantsStudents => 'Students';

  @override
  String get participantsEmpty => 'No participants found.';

  @override
  String get principalEmpty => 'No lessons recorded in this plan.';

  @override
  String get lessonAttachments => 'Attachments';

  @override
  String get attachmentOpenError => 'Couldn\'t open the downloaded file.';

  @override
  String attachmentDownloaded(String name) {
    return 'Downloaded $name.';
  }

  @override
  String get openButton => 'Open';

  @override
  String attachmentSavedWithoutReader(String ext) {
    return 'File saved to the Downloads folder, but no app on this device can open $ext. Install a reader and try again.';
  }

  @override
  String attachmentSavedInDocuments(String ext) {
    return 'File saved in SPIGAA Documents (available in Files under On My iPhone), but no app can open $ext. Install a reader and try again.';
  }

  @override
  String attachmentWithoutReader(String ext) {
    return 'No app on this device can open $ext. Install a reader and try again.';
  }

  @override
  String get attachmentFileType => 'this file';

  @override
  String get classNewsEmpty => 'No news in this class.';

  @override
  String get attendanceTotalAbsences => 'Absences recorded';

  @override
  String get attendanceMaxAbsences => 'Maximum allowed';

  @override
  String attendanceRemainingAbsences(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count absences remain',
      one: '1 absence remains',
    );
    return '$_temp0';
  }

  @override
  String get attendanceLimitReached => 'Absence limit reached';

  @override
  String get attendancePresent => 'Present';

  @override
  String attendanceAbsenceCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count absences',
      one: '1 absence',
    );
    return '$_temp0';
  }

  @override
  String get attendanceUnavailable => 'Attendance is not available for this class.';

  @override
  String get attendanceEmpty => 'No absences recorded.';

  @override
  String get attendanceTitle => 'Attendance';

  @override
  String get attendanceUnlinked => 'Link SIGAA to see your attendance.';

  @override
  String get attendanceLoadingTitle => 'Loading attendance';

  @override
  String attendanceLoadingSubject(String subject, int current, int total) {
    return 'Loading attendance for $subject ($current of $total)';
  }

  @override
  String attendanceLoadingCount(int completed, int total) {
    return 'Subjects loaded: $completed of $total';
  }

  @override
  String get attendanceSubjectLoadFailed => 'Couldn\'t load attendance for this class.';

  @override
  String get activitiesCardTitle => 'My activities';

  @override
  String get activitiesEmpty => 'No activities registered.';

  @override
  String get activitiesUnlinked => 'Link SIGAA to see your activities.';

  @override
  String get tasksEmpty => 'No tasks in this class.';

  @override
  String get taskYourSubmission => 'Your submission';

  @override
  String get taskNoSubmissionContent => 'No submission details were provided by SIGAA.';

  @override
  String get taskSubmissionComments => 'Your comments';

  @override
  String get taskCorrection => 'Correction';

  @override
  String get taskNoCorrection => 'This submission has not been corrected yet.';

  @override
  String taskGrade(String grade) {
    return 'Grade: $grade';
  }

  @override
  String get taskTeacherComments => 'Teacher comments';

  @override
  String get taskDownloadFile => 'Download file';

  @override
  String get taskDeliveryTitle => 'Prepare task delivery';

  @override
  String get taskChooseFile => 'Attachment';

  @override
  String get taskSelectAttachment => 'Attach photo or file';

  @override
  String get taskReplaceAttachment => 'Change attachment';

  @override
  String get taskCommentsVisibleToTeacher => 'Comments visible to the instructor:';

  @override
  String get taskLocalOnlyNotice => 'Choose a photo or file up to 10 MB.';

  @override
  String get taskSelectFile => 'Choose file';

  @override
  String get taskSelectPhoto => 'Choose photo or video';

  @override
  String get taskReplacePhoto => 'Choose a different photo';

  @override
  String get taskOpeningPicker => 'Opening file picker…';

  @override
  String get taskRemoveFile => 'Remove selected file';

  @override
  String get taskReplaceFile => 'Choose a different file';

  @override
  String get taskSubmit => 'Submit task';

  @override
  String get taskSubmitting => 'Submitting…';

  @override
  String get taskSubmitReadyNotice =>
      'The selected file and comments will be sent to your teacher.';

  @override
  String get taskSubmitSuccess => 'Task submitted successfully.';

  @override
  String get taskSubmitError =>
      'Could not confirm task submission. Check SIGAA before trying again.';

  @override
  String get taskFilePickerError => 'The file picker could not be opened. Try again.';

  @override
  String get taskFileTooLarge => 'This file is larger than the 10 MB limit. Choose a smaller file.';

  @override
  String get quizzesEmpty => 'No quizzes in this class.';

  @override
  String get quizStartAttempt => 'Start attempt';

  @override
  String get quizResumeAttempt => 'Resume attempt';

  @override
  String get quizViewResult => 'View submitted result';

  @override
  String get quizActiveAttempt =>
      'You started this attempt but have not sent it yet. You can resume it while there is time.';

  @override
  String get quizInstructions => 'Instructions';

  @override
  String get quizDisclosureTitle => 'Before you start';

  @override
  String get quizDisclosureBody =>
      'Starting the quiz counts one attempt in SIGAA immediately. If the connection drops, you can resume the same attempt while time remains.\n\nThe app is not responsible for failures, wrong answers, lost attempts, or any other problem caused by answering or sending the quiz through the app. By continuing, you acknowledge and accept this risk.';

  @override
  String get quizDisclosureAccept => 'I understand and accept';

  @override
  String get quizCancel => 'Cancel';

  @override
  String quizQuestionProgress(int answered, int total) {
    return '$answered of $total answered';
  }

  @override
  String get quizUnsupportedQuestion => 'This question type cannot be answered in the app.';

  @override
  String get quizAnswerTextHint => 'Type your answer';

  @override
  String get quizAnswerRequired => 'Answer every question before sending.';

  @override
  String get quizSubmitBlockedUnsupported =>
      'Sending is disabled because the quiz has a question type the app cannot answer.';

  @override
  String get quizSubmit => 'Send answers';

  @override
  String get quizSubmitting => 'Sending…';

  @override
  String get quizConfirmTitle => 'Send quiz?';

  @override
  String quizConfirmBody(int answered, int total) {
    return 'You answered $answered of $total questions. Sending is final and uses this attempt. Continue?';
  }

  @override
  String get quizConfirmSend => 'Send';

  @override
  String get quizSubmitError =>
      'Could not confirm the submission. Check SIGAA before trying again.';

  @override
  String get quizSentNotice => 'SIGAA accepted the submission.';

  @override
  String get quizResultTitle => 'Submitted result';

  @override
  String get quizResultEmpty => 'SIGAA did not provide a result summary.';

  @override
  String get quizResultScore => 'Score';

  @override
  String get quizResultFeedback => 'General feedback';

  @override
  String get quizResultSentAt => 'Sent at';

  @override
  String get quizLoadIntro => 'Opening quiz…';

  @override
  String get quizLoadAttempt => 'Opening attempt…';

  @override
  String get quizAttemptTimerMissing => 'SIGAA did not report the remaining time.';

  @override
  String get statusDelivered => 'Submitted';

  @override
  String get statusPending => 'Pending';

  @override
  String get statusAnswered => 'Answered';

  @override
  String get statusAvailable => 'Available';

  @override
  String get statusScheduled => 'Scheduled';

  @override
  String get statusUnavailable => 'Unavailable';

  @override
  String get newsCardTitle => 'News';

  @override
  String get newsSeeAll => 'See all';

  @override
  String get newsUnlinked => 'Link SIGAA to see the news.';

  @override
  String get newsEmpty => 'No news available.';

  @override
  String get newsCoordination => 'Coordination';

  @override
  String get newsOpenLink => 'Open link';

  @override
  String get newsLinkError => 'Couldn\'t open the link.';

  @override
  String get widgetTitle => 'Today\'s classes';

  @override
  String get widgetLoginPrompt => 'Sign in on the app.';

  @override
  String get widgetEmptyToday => 'No classes today.';

  @override
  String get widgetUpdatedPrefix => 'Updated';

  @override
  String get updateTitle => 'Updates';

  @override
  String updateCurrentVersion(Object build, Object version) {
    return 'Current version: $version ($build)';
  }

  @override
  String get updateCurrentVersionUnknown => 'Current version unavailable';

  @override
  String get updateCheckButton => 'Check for updates';

  @override
  String get updateChecking => 'Checking for updates…';

  @override
  String get updateUpToDate => 'SPIGAA is up to date.';

  @override
  String updateAvailableVersion(Object version) {
    return 'Update available: $version';
  }

  @override
  String get updateAvailableTitle => 'Update available';

  @override
  String updateAvailableBody(Object build, Object version) {
    return 'Version $version (build $build) is available.';
  }

  @override
  String updateDownloadSize(Object size) {
    return 'Download size: $size';
  }

  @override
  String get updateReleaseNotes => 'What\'s new';

  @override
  String get updateDownloadButton => 'Download and install';

  @override
  String get updateDownloading => 'Downloading update…';

  @override
  String updateDownloadProgress(Object percent) {
    return 'Downloading: $percent%';
  }

  @override
  String get updateInstallButton => 'Install';

  @override
  String get updateInstallReady => 'Download complete. Ready to install.';

  @override
  String get updateInstalling => 'Starting the Android installer…';

  @override
  String get updateLater => 'Later';

  @override
  String get updateSkipVersion => 'Skip this version';

  @override
  String get updateReviewButton => 'Review update';

  @override
  String get updateOpenSettings => 'Open settings';

  @override
  String get updatePermissionRequired => 'Allow installing apps from this source to continue.';

  @override
  String get updatePermissionDenied =>
      'Permission was not granted. Allow installing apps from this source, then try again.';

  @override
  String get updatePermissionSettingsFailed =>
      'Could not open Android settings. Allow installs for this app in system settings, then try again.';

  @override
  String get updateErrorNetwork => 'Could not check for updates. Check your connection.';

  @override
  String get updateErrorInvalid => 'The update manifest is invalid.';

  @override
  String get updateErrorChecksum => 'The download failed integrity verification.';

  @override
  String get updateErrorStorage => 'Could not save the update.';

  @override
  String get updateErrorInstall => 'Could not start the installation.';

  @override
  String get updateErrorGeneric => 'Could not check for updates.';

  @override
  String get updateInstallNowButton => 'Install now';

  @override
  String get gradesDiagnosticExportTooltip => 'Export grades diagnostic';

  @override
  String gradesDiagnosticExportSaved(String path) {
    return 'Diagnostic saved at $path';
  }

  @override
  String get gradesDiagnosticExportFailed => 'Could not export the diagnostic.';
}
