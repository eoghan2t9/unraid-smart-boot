<?PHP
$action  = $_POST['action'] ?? '';
$cfgDir  = '/boot/config/plugins/smart-boot-recovery';
$cfgFile = "$cfgDir/settings.cfg";
$mgrBin  = '/usr/local/emhttp/plugins/smart-boot-recovery/scripts/backup-manager.sh';

function sbr_clean_path($val, $fallback) {
  $val = trim((string)$val);
  // Allow only safe absolute filesystem paths
  if ($val === '' || $val[0] !== '/' || strpos($val, '..') !== false || !preg_match('#^[A-Za-z0-9_./ -]+$#', $val)) {
    return $fallback;
  }
  return rtrim($val, '/');
}

switch ($action) {
  case 'save_settings':
    $serial   = ($_POST['serialbzcheck'] ?? '0') === '1';
    $netfirst = ($_POST['netrecoverfirst'] ?? '0') === '1';

    if ($serial)   @touch('/boot/config/serialbzcheck');   else @unlink('/boot/config/serialbzcheck');
    if ($netfirst) @touch('/boot/config/netrecoverfirst'); else @unlink('/boot/config/netrecoverfirst');

    $backupDir  = sbr_clean_path($_POST['backup_dir'] ?? '', '/mnt/user/backups/smart-boot-recovery');
    $appdataDir = sbr_clean_path($_POST['appdata_dir'] ?? '', '/mnt/user/appdata');
    $domainsDir = sbr_clean_path($_POST['domains_dir'] ?? '', '/mnt/user/domains');
    $stopDock   = (($_POST['stop_dockers'] ?? '1') === '1') ? '1' : '0';
    $incVdisks  = (($_POST['include_vdisks'] ?? '0') === '1') ? '1' : '0';
    $excRecImg  = (($_POST['exclude_rec_img'] ?? '1') === '1') ? '1' : '0';
    $keepCount  = max(1, min(50, intval($_POST['keep_count'] ?? 5)));

    @mkdir($cfgDir, 0755, true);
    $content = ""
      . "BACKUP_DIR=\"$backupDir\"\n"
      . "APPDATA_DIR=\"$appdataDir\"\n"
      . "DOMAINS_DIR=\"$domainsDir\"\n"
      . "STOP_DOCKERS=\"$stopDock\"\n"
      . "INCLUDE_VDISKS=\"$incVdisks\"\n"
      . "EXCLUDE_REC_IMG=\"$excRecImg\"\n"
      . "KEEP_COUNT=\"$keepCount\"\n";
    file_put_contents($cfgFile, $content);
    echo "Settings saved.\n";
    break;

  case 'rebuild':
    @unlink('/boot/recovery/version');
    $out = [];
    $rc  = 0;
    exec('/bin/bash /boot/recovery/auto-update-recovery.sh 2>&1', $out, $rc);
    if (is_file('/boot/recovery/auto-update.log')) {
      $lines = array_slice(file('/boot/recovery/auto-update.log'), -15);
      echo implode('', $lines);
    } else {
      echo implode("\n", $out);
    }
    echo "\nExit code: $rc\n";
    break;

  case 'verify':
    $out = [];
    $rc  = 0;
    exec('/bin/bash /boot/recovery/verify-integrity.sh /boot 2>&1', $out, $rc);
    echo implode("\n", $out) . "\n";
    break;

  case 'start_backup':
    $target = $_POST['target'] ?? '';
    if (!in_array($target, ['flash', 'docker', 'vm', 'all'], true)) {
      http_response_code(400);
      echo "Invalid backup target.\n";
      break;
    }
    $cmd = '/bin/bash ' . escapeshellarg($mgrBin) . ' backup ' . escapeshellarg($target) . ' >/dev/null 2>&1 &';
    exec($cmd);
    echo "Started '$target' backup in background. Check the Backup & Restore Log below for progress.\n";
    break;

  case 'verify_backup':
    $archive = $_POST['archive'] ?? '';
    $out = [];
    $rc  = 0;
    exec('/bin/bash ' . escapeshellarg($mgrBin) . ' verify ' . escapeshellarg($archive) . ' 2>&1', $out, $rc);
    echo implode("\n", $out) . "\n";
    break;

  case 'restore_backup':
    $archive = $_POST['archive'] ?? '';
    $cmd = '/bin/bash ' . escapeshellarg($mgrBin) . ' restore ' . escapeshellarg($archive) . ' >/dev/null 2>&1 &';
    exec($cmd);
    echo "Started restore in background for " . basename($archive) . ". Watch the Backup & Restore Log below.\n";
    break;

  case 'delete_backup':
    $archive = $_POST['archive'] ?? '';
    $out = [];
    $rc  = 0;
    exec('/bin/bash ' . escapeshellarg($mgrBin) . ' delete ' . escapeshellarg($archive) . ' 2>&1', $out, $rc);
    echo implode("\n", $out) . "\n";
    break;

  case 'tail_backup_log':
    if (is_file('/boot/recovery/backup.log')) {
      $lines = array_slice(file('/boot/recovery/backup.log'), -50);
      echo implode('', $lines);
    } else {
      echo "No backup/restore jobs recorded yet.\n";
    }
    break;

  default:
    http_response_code(400);
    echo "Unknown action.\n";
    break;
}
?>
