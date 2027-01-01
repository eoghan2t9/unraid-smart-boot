<?PHP
$action = $_POST['action'] ?? '';

switch ($action) {
  case 'save_settings':
    $serial   = ($_POST['serialbzcheck'] ?? '0') === '1';
    $netfirst = ($_POST['netrecoverfirst'] ?? '0') === '1';

    if ($serial) {
      @touch('/boot/config/serialbzcheck');
    } else {
      @unlink('/boot/config/serialbzcheck');
    }

    if ($netfirst) {
      @touch('/boot/config/netrecoverfirst');
    } else {
      @unlink('/boot/config/netrecoverfirst');
    }
    echo "Settings saved.\n";
    break;

  case 'rebuild':
    // Force rebuild by clearing the version stamp, then invoke auto-update-recovery.sh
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

  default:
    http_response_code(400);
    echo "Unknown action.\n";
    break;
}
?>
