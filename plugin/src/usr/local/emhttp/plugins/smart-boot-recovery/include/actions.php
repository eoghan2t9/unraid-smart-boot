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

  case 'upload_inspect_config':
    header('Content-Type: application/json');
    if (empty($_FILES['config_archive']) || $_FILES['config_archive']['error'] !== UPLOAD_ERR_OK) {
      http_response_code(400);
      echo json_encode(['ok' => false, 'error' => 'Upload failed or no file selected.']);
      break;
    }
    $origName = basename($_FILES['config_archive']['name']);
    $lower    = strtolower($origName);
    if (!preg_match('/\.(zip|tar\.zst|tar\.gz|tgz)$/', $lower)) {
      http_response_code(400);
      echo json_encode(['ok' => false, 'error' => 'Unsupported file type. Upload a .zip, .tar.zst, or .tar.gz archive.']);
      break;
    }
    $upDir = '/tmp/sbr-upload';
    @mkdir($upDir, 0700, true);
    // Clean previous staged uploads
    foreach (glob("$upDir/*") ?: [] as $old) @unlink($old);
    $ext = preg_match('/\.tar\.zst$/', $lower) ? '.tar.zst' : (preg_match('/\.tar\.gz$/', $lower) ? '.tar.gz' : (preg_match('/\.tgz$/', $lower) ? '.tgz' : '.zip'));
    $staged = "$upDir/staged-config$ext";
    if (!move_uploaded_file($_FILES['config_archive']['tmp_name'], $staged)) {
      http_response_code(500);
      echo json_encode(['ok' => false, 'error' => 'Failed to stage uploaded archive.']);
      break;
    }
    $out = [];
    $rc  = 0;
    exec('/bin/bash ' . escapeshellarg($mgrBin) . ' inspect-config ' . escapeshellarg($staged) . ' 2>&1', $out, $rc);
    if ($rc !== 0) {
      @unlink($staged);
      http_response_code(400);
      echo json_encode(['ok' => false, 'error' => implode(' ', $out)]);
      break;
    }
    $info = json_decode(implode('', $out), true);
    if (!is_array($info)) {
      @unlink($staged);
      http_response_code(500);
      echo json_encode(['ok' => false, 'error' => 'Failed to parse archive inspection output.']);
      break;
    }
    $info['staged'] = basename($staged);
    $info['filename'] = $origName;
    echo json_encode($info);
    break;

  case 'apply_config_restore':
    $stagedName = basename($_POST['staged'] ?? '');
    $stagedPath = "/tmp/sbr-upload/$stagedName";
    if ($stagedName === '' || !is_file($stagedPath)) {
      http_response_code(400);
      echo "ERROR: No staged config archive found. Please upload and inspect the archive again.\n";
      break;
    }
    $allowed = ['disks', 'network', 'docker', 'vm', 'plugins', 'keys'];
    $reqCats = array_filter(explode(',', (string)($_POST['categories'] ?? '')), function($c) use ($allowed) {
      return in_array($c, $allowed, true);
    });
    if (count($reqCats) === 0) {
      http_response_code(400);
      echo "ERROR: Please select at least one category to restore.\n";
      break;
    }
    $catArg = implode(',', $reqCats);
    $out = [];
    $rc  = 0;
    exec('/bin/bash ' . escapeshellarg($mgrBin) . ' restore-config ' . escapeshellarg($stagedPath) . ' ' . escapeshellarg($catArg) . ' 2>&1', $out, $rc);
    @unlink($stagedPath);
    echo implode("\n", $out) . "\n";
    if ($rc === 0) {
      echo "\nSUCCESS: Config restored! Reboot your server now to bring your disks, network, Dockers, VMs, and plugins back online.\n";
    }
    break;

  case 'reboot_server':
    exec('/sbin/reboot >/dev/null 2>&1 &');
    echo "Reboot command sent. Your server will restart momentarily...\n";
    break;

  case 'snapshot_create':
    $snapBin = '/usr/local/emhttp/plugins/smart-boot-recovery/scripts/pre-upgrade-snapshot.sh';
    $out = [];
    $rc  = 0;
    exec('/bin/bash ' . escapeshellarg($snapBin) . ' create-now 2>&1', $out, $rc);
    echo implode("\n", $out) . "\n";
    break;

  case 'snapshot_rollback':
    $snapBin = '/usr/local/emhttp/plugins/smart-boot-recovery/scripts/pre-upgrade-snapshot.sh';
    $ver = preg_replace('/[^A-Za-z0-9._-]/', '', (string)($_POST['version'] ?? ''));
    $restoreCfg = (($_POST['restore_config'] ?? '0') === '1') ? '1' : '0';
    if ($ver === '') {
      http_response_code(400);
      echo "ERROR: Invalid snapshot version.\n";
      break;
    }
    $out = [];
    $rc  = 0;
    exec('/bin/bash ' . escapeshellarg($snapBin) . ' rollback ' . escapeshellarg($ver) . ' ' . escapeshellarg($restoreCfg) . ' 2>&1', $out, $rc);
    echo implode("\n", $out) . "\n";
    break;

  case 'snapshot_delete':
    $snapBin = '/usr/local/emhttp/plugins/smart-boot-recovery/scripts/pre-upgrade-snapshot.sh';
    $ver = preg_replace('/[^A-Za-z0-9._-]/', '', (string)($_POST['version'] ?? ''));
    if ($ver === '') {
      http_response_code(400);
      echo "ERROR: Invalid snapshot version.\n";
      break;
    }
    $out = [];
    $rc  = 0;
    exec('/bin/bash ' . escapeshellarg($snapBin) . ' delete ' . escapeshellarg($ver) . ' 2>&1', $out, $rc);
    echo implode("\n", $out) . "\n";
    break;

  default:
    http_response_code(400);
    echo "Unknown action.\n";
    break;
}
?>
