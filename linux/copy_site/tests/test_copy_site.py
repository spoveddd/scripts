"""Offline regressions. Real panel/MySQL commands are never invoked.

Run: python3 -m unittest discover -s tests -v
"""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import types
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'copy_site.sh'
CODE = SCRIPT.read_text(encoding='utf-8').split("<<'COPY_SITE_PYTHON'\n", 1)[1].split('\nCOPY_SITE_PYTHON\n', 1)[0]
H = types.ModuleType('copy_site_embedded')
exec(compile(CODE, str(SCRIPT) + ':embedded', 'exec'), H.__dict__)
BASH = r'C:\Program Files\Git\bin\bash.exe' if os.name == 'nt' else shutil.which('bash')


class ConfigTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.source = self.root / 'source'
        self.stage = self.root / 'stage'
        self.target = self.root / 'target'
        self.source.mkdir()

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, rel, text):
        f = self.source / rel
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text('<?php\n' + text, encoding='utf-8')
        return f

    def wp(self, extra=''):
        return self.write('wp-config.php', '''// define('DB_NAME', 'commented_db');
define ('DB_NAME', "source_db"); define("DB_USER", 'source_user');
define('DB_PASSWORD', 'it\\'s\\\\old'); define('DB_HOST', 'db.example:3307');
$table_prefix = "custom_";
''' + extra)

    def rewrite(self, cms, info=None, storage=''):
        info = info or H.read_cms(cms, self.source)
        shutil.copytree(self.source, self.stage)
        creds = dict(db='new_db', user='new_user', password="p'\\&|word")
        H.rewrite(info, self.stage, self.target, creds, 'new.example', storage)
        return info, creds

    def test_mixed_quotes_comments_and_escapes(self):
        self.wp()
        info = H.read_cms('wordpress', self.source)
        self.assertEqual(info['db'], 'source_db')
        self.assertEqual(info['password'], "it's\\old")
        self.assertEqual(info['prefix'], 'custom_')

    def test_rewrite_password_and_host_verified(self):
        self.wp()
        _, creds = self.rewrite('wordpress')
        info = H.read_cms('wordpress', self.stage)
        self.assertEqual(info['password'], creds['password'])
        self.assertEqual(info['host'], 'localhost')
        self.assertEqual(info['db'], 'new_db')
        self.assertFalse((self.stage / 'wp-config.php.bak').exists())
        self.assertEqual(H.read_cms('wordpress', self.source)['db'], 'source_db')

    def test_dynamic_credentials_fail_before_changes(self):
        f = self.wp()
        f.write_text(f.read_text().replace('"source_db"', "getenv('DATABASE')"))
        with self.assertRaises(ValueError):
            H.read_cms('wordpress', self.source)

    def test_double_quoted_interpolation_rejected(self):
        with self.assertRaises(ValueError): H.unquote('"$password"')
        self.assertEqual(H.unquote(r'"\$literal"'), '$literal')

    def test_wordpress_absolute_paths_rebased(self):
        self.wp("define('ABSPATH', __DIR__ . '/');\ndefine('WP_CONTENT_DIR', ABSPATH . 'wp-content');\n")
        self.rewrite('wordpress')
        _, entries = H.parse(self.stage / 'wp-config.php')
        self.assertEqual(entries['ABSPATH'][2], str(self.target) + '/')
        self.assertEqual(entries['WP_CONTENT_DIR'][2], str(self.target / 'wp-content'))

    def test_joomla_properties_and_paths(self):
        (self.source / 'administrator').mkdir()
        self.write('configuration.php', """class JConfig {
public string $db = 'old'; public $user = 'old_user';
public $password = 'old_pass'; public $host = 'remote';
public $log_path = '/old/logs'; public $tmp_path = '/old/tmp'; public $live_site = '';
}""")
        self.rewrite('joomla')
        values = H.parse(self.stage / 'configuration.php')[1]
        self.assertEqual(values['host'][2], 'localhost')
        self.assertEqual(values['tmp_path'][2], str(self.target / 'tmp'))
        self.assertEqual(values['live_site'][2], 'https://new.example')

    def test_dle_mixed_quotes_and_array_url(self):
        self.write('engine/data/dbconfig.php', '''define("DBNAME", 'old'); define("DBUSER", 'user');
define ("DBPASS", 'old\\'pass'); define('DBHOST', 'oldhost');''')
        self.write('engine/data/config.php', "$config = array('http_home_url' => 'http://old.example/');")
        self.rewrite('dle')
        values = H.parse(self.stage / 'engine/data/config.php')[1]
        self.assertEqual(values['http_home_url'][2], 'https://new.example/')

    def test_opencart_storage_constants_and_renamed_admin(self):
        storage = self.root / 'old-storage'
        storage.mkdir()
        body = """define('DB_DATABASE', 'old'); define('DB_USERNAME', 'user');
define('DB_PASSWORD', 'pass'); define('DB_HOSTNAME', 'remote'); define('DB_PORT', 3307);
define('HTTP_SERVER', 'http://old/'); define('HTTPS_SERVER', 'https://old/');
define('HTTP_CATALOG', 'http://old/');
define('DIR_STORAGE', %s); define('DIR_CACHE', DIR_STORAGE . 'cache/');
define('DIR_SYSTEM', %s);
""" % (H.literal(str(storage) + '/'), H.literal(str(self.source / 'system') + '/'))
        self.write('config.php', body)
        self.write('private-admin/config.php', body)
        (self.source / 'private-admin/controller').mkdir()
        (self.source / 'private-admin/index.php').touch()
        dest_storage = self.root / 'new-storage'
        self.rewrite('opencart', storage=str(dest_storage))
        values = H.parse(self.stage / 'private-admin/config.php')[1]
        self.assertEqual(values['HTTP_SERVER'][2], 'https://new.example/private-admin/')
        self.assertEqual(values['HTTP_CATALOG'][2], 'https://new.example/')
        self.assertEqual(values['DIR_CACHE'][2], str(dest_storage / 'cache') + '/')
        self.assertEqual(values['DB_PORT'][2], '3306')

    def test_defaults_quote_newlines_and_socket(self):
        f = self.root / 'mysql.cnf'
        H.mysql_defaults(dict(host='localhost:/run/mysql.sock', user='usr', password='p"\\\nword'), f)
        text = f.read_text()
        self.assertIn('socket="/run/mysql.sock"', text)
        self.assertIn('password="p\\"\\\\\\nword"', text)

    def test_sql_strings_unchanged_definers_removed_schema_rebased(self):
        f = self.root / 'dump.sql'
        data = "INSERT INTO `x` VALUES ('DEFINER=`old`@`localhost` and `old_db`.`table`');\n"
        f.write_text("USE `old_db`;\n" + data + "/*!50017 DEFINER=`old`@`localhost` */\nCREATE VIEW `v` AS SELECT * FROM `old_db`.`x`;\n")
        H.sanitize_dump(f, 'old_db', 'new_db')
        text = f.read_text()
        self.assertIn(data, text)
        self.assertIn('USE `new_db`;', text)
        self.assertIn('FROM `new_db`.`x`', text)
        self.assertNotIn('/*!50017 DEFINER=', text)

    def test_panel_table_keeps_empty_alias_column(self):
        columns = [('ID', 8), ('SERVER_NAME', 24), ('ALIASES', 32), ('OWNER', 24), ('MODE', 12), ('PHP_VERSION', 16), ('IPS', 20), ('DOCUMENT_ROOT', 0)]
        def line(vals): return ''.join(v.ljust(w) for v, (_, w) in zip(vals, columns))
        f = self.root / 'table'
        f.write_text(line([x[0] for x in columns]) + '\n' + line(['1', 'old.example', '', 'owner', 'fcgi', '82', '203.0.113.7', '/var/www/owner/data/www/custom']) + '\n')
        row = H.table(f)[0]
        self.assertEqual(row['MODE'], 'fcgi')
        self.assertEqual(row['PHP_VERSION'], '82')
        self.assertEqual(row['ALIASES'], '')
        self.assertTrue(row['DOCUMENT_ROOT'].endswith('/custom'))

    def test_equal_or_nested_paths_rejected(self):
        for dest in (self.source, self.source / 'nested', self.root):
            with self.assertRaises(ValueError):
                H.main(['paths', str(self.source), str(dest)])

    def test_symlink_to_external_source_is_rejected(self):
        external = self.root / 'external'
        external.mkdir()
        try:
            (self.source / 'link').symlink_to(external, target_is_directory=True)
        except OSError:
            self.skipTest('Creating symlinks is unavailable')
        shutil.copytree(self.source, self.stage, symlinks=True)
        with self.assertRaises(ValueError):
            H.main(['symlinks', str(self.stage), str(self.source), str(self.target), '', ''])


@unittest.skipUnless(BASH, 'Bash is required')
class ShellTests(unittest.TestCase):
    def run_bash(self, code, env=None, expected=0):
        e = os.environ.copy()
        e.update(SCRIPT=SCRIPT.as_posix(), PYTHON_EXE=Path(sys.executable).as_posix(), PYTHONUTF8='1', PYTHONIOENCODING='utf-8')
        e.update(env or {})
        result = subprocess.run([BASH, '-c', 'source "$SCRIPT"\npython3() { "$PYTHON_EXE" "$@"; }\n' + code], env=e, text=True, encoding='utf-8', capture_output=True)
        self.assertEqual(result.returncode, expected, result.stdout + '\n' + result.stderr)
        return result

    def test_domain_validation_and_normalization(self):
        self.run_bash('[[ $(normalize_domain EXAMPLE.COM.) == example.com ]]; ! normalize_domain ..; ! normalize_domain bad_domain.example')

    def test_full_hestia_name_boundaries(self):
        self.run_bash('''CONTROL_PANEL=hestia OWNER=admin ENGINE_USER_MAX=32
validate_db_identifiers "$(printf 'a%.0s' {1..57})" "$(printf 'a%.0s' {1..26})"
! validate_db_identifiers "$(printf 'a%.0s' {1..58})" short
! validate_db_identifiers short "$(printf 'a%.0s' {1..27})"
''')

    def test_fastpanel_database_and_login_separate_limits(self):
        self.run_bash('''CONTROL_PANEL=fastpanel OWNER=owner ENGINE_USER_MAX=128
validate_db_identifiers "$(printf 'a%.0s' {1..64})" "$(printf 'a%.0s' {1..16})"
! validate_db_identifiers db "$(printf 'a%.0s' {1..17})"
''')

    def test_rsync_exit_status_not_masked(self):
        self.run_bash('''LOG_FILE=/dev/null
rsync() { return 23; }
if copy_tree /source /target; then exit 99; else [[ $? == 23 ]]; fi
''')

    def test_fastpanel_database_uses_exit_code(self):
        self.run_bash('''CONTROL_PANEL=fastpanel LOG_FILE=/dev/null DB_SERVER=7 DB_NAME=new DB_USER=usr DB_PASS=secret OWNER=owner TARGET=new.example
mogwai() { return 0; }
create_panel_db
mogwai() { printf 'operation not successful'; return 1; }
if create_panel_db; then exit 99; else [[ $? == 1 ]]; fi
''')

    def test_new_fastpanel_user_is_tracked_if_site_creation_fails(self):
        self.run_bash('''CONTROL_PANEL=fastpanel LOG_FILE=/dev/null OWNER=new_owner TARGET=new.example TARGET_IP=203.0.113.7 RUN_DIR=/unused
id() { return 1; }
helper() { if [[ "$3" == handler ]]; then echo fcgi; else echo 82; fi; }
mogwai() { if [[ "$1 $2" == 'users create' ]]; then return 0; else return 3; fi; }
if create_panel_site; then exit 99; else [[ $? == 3 ]]; fi
$USER_CREATED
[[ ${#USER_PASS} == 32 ]]
''')

    def test_no_certificate_without_dns(self):
        self.run_bash('''CONTROL_PANEL=fastpanel TARGET=new.example OWNER=owner LOG_FILE=/dev/null
mogwai() { exit 99; }
DNS_OK=false
request_ssl
[[ "$SSL_STATUS" == skipped ]]
DNS_OK=true DNS_SKIP=true
request_ssl
[[ "$SSL_STATUS" == skipped ]]
DNS_SKIP=false NO_SSL=true
request_ssl
[[ "$SSL_STATUS" == skipped ]]
''')

    def test_ssl_error_not_reported_as_issued(self):
        self.run_bash('''CONTROL_PANEL=fastpanel TARGET=new.example OWNER=owner LOG_FILE=/dev/null DNS_OK=true
mogwai() { printf 'certificate error'; return 1; }
request_ssl
[[ "$SSL_STATUS" == failed ]]
''')

    def test_selected_php_runs_wp_cli(self):
        self.run_bash('''OWNER=owner PHP_BIN=/opt/php82/bin/php WP_CLI=/local/wp-cli.phar STAGE=/stage LOG_FILE=/dev/null
runuser() { [[ "$*" == '-u owner -- /opt/php82/bin/php /local/wp-cli.phar --path=/stage '* ]]; }
run_wp search-replace old.example new.example --precise
''')

    def test_dns_requires_both_domain_and_www(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.run_bash(r'''RUN_DIR=$(realpath "$CASE_ROOT"); LOG_FILE=/dev/null TARGET=new.example.com TARGET_IP=203.0.113.7
dig() {
    if [[ "$*" == *' AAAA '* ]]; then return 0; fi
    if [[ "$*" == *' www.new.example.com '* ]]; then return 0; fi
    echo 203.0.113.7
}
check_dns
! $DNS_OK
dig() { if [[ "$*" == *' A '* ]]; then echo 203.0.113.7; fi; }
check_dns
$DNS_OK
dig() { if [[ "$*" == *' A '* ]]; then echo 203.0.113.99; fi; }
check_dns
! $DNS_OK
''', env={'CASE_ROOT': Path(tmp).as_posix()})

    def test_hestia_rollback_passes_full_database_name(self):
        self.run_bash('''CONTROL_PANEL=hestia OWNER=admin ACTUAL_DB=admin_copy_a1b2c3d LOG_FILE=/dev/null
v-delete-database() { [[ "$*" == 'admin admin_copy_a1b2c3d' ]]; }
delete_panel_db
''')

    def test_panel_list_error_is_not_treated_as_missing(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.run_bash('''RUN_DIR="$CASE_ROOT" LOG_FILE=/dev/null CONTROL_PANEL=fastpanel
mogwai() { return 7; }
if lookup_site target.example; then exit 99; else [[ $? == 1 ]]; fi
''', env={'CASE_ROOT': Path(tmp).as_posix()})


@unittest.skipUnless(BASH, 'Bash is required')
class WorkflowTests(unittest.TestCase):
    def execute_case(self, failure='', dry_run=False, cms='dle'):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        home = root / 'home'
        source, target = home / 'source', home / 'target'
        source.mkdir(parents=True)
        target.mkdir()
        if cms == 'dle':
            config = source / 'engine/data/dbconfig.php'
            config.parent.mkdir(parents=True)
            config.write_text("<?php\ndefine('DBNAME', 'source_db'); define('DBUSER', 'source_user'); define('DBPASS', 'source_pass'); define('DBHOST', 'localhost');\n")
            (config.parent / 'config.php').write_text("<?php\n$config = array('http_home_url' => 'https://old.example/');\n")
        else:
            config = source / 'wp-config.php'
            config.write_text("<?php\ndefine('DB_NAME', 'source_db'); define('DB_USER', 'source_user'); define('DB_PASSWORD', 'source_pass'); define('DB_HOST', 'localhost'); $table_prefix='wp_';\n")
        (source / '.htaccess').write_text('new rules')
        (source / 'index.php').write_text('source index')
        (target / 'index.php').write_text('old target index')
        (target / '.user.ini').write_text('old private settings')
        (target / '.htaccess').write_text('old rules')
        original_source = {str(f.relative_to(source)): f.read_bytes() for f in source.rglob('*') if f.is_file()}
        original_target = {str(f.relative_to(target)): f.read_bytes() for f in target.rglob('*') if f.is_file()}
        for name, path in [('source-site', source), ('target-site', target)]:
            (root / (name + '.json')).write_text(json.dumps(dict(name='old.example' if name == 'source-site' else 'new.example', owner='owner', path=path.as_posix(), id='1', handler='fcgi', php='82', ip='203.0.113.7')))
        code = r'''
source "$SCRIPT"
python3() { "$PYTHON_EXE" "$@"; }
if command -v cygpath >/dev/null; then canonical() { cygpath -au "$1"; }; fi
require_root() { :; }; require_tools() { :; }; lock_run() { :; }
init_runtime() {
    CASE_ROOT=$(canonical "$CASE_ROOT")
    RUN_DIR="$CASE_ROOT/run"; mkdir "$RUN_DIR"
    LOG_FILE="$CASE_ROOT/copy.log"; : >"$LOG_FILE"
    trap finish EXIT
}
detect_control_panel() { CONTROL_PANEL=fastpanel; }
check_panel_compatibility() { :; }
lookup_site() {
    if [[ "$1" == old.example ]]; then cat "$CASE_ROOT/source-site.json"
    elif [[ "$1" == new.example ]]; then cat "$CASE_ROOT/target-site.json"
    else return 3; fi
}
check_dns() { DNS_OK=false; }
check_target_home() { :; }
select_db_server() { DB_SERVER=7; }
check_space() { :; }
id() { if [[ "${1:-}" == -gn ]]; then echo owner; else return 0; fi; }
chown() { :; }
mysql() {
    case "$*" in
        *CHARACTER_MAXIMUM_LENGTH*) echo 32;;
        *'SELECT COUNT('* ) echo 0;;
        *'SUM(data_length'* ) echo 1024;;
        *'SELECT CONCAT('* ) echo 'local:3306:/test/mysql';;
        *'SELECT 1'*) echo 1;;
        *) cat >/dev/null; echo import >>"$CASE_ROOT/mutations";;
    esac
}
mysqldump() {
    echo dump >>"$CASE_ROOT/mutations"
    printf 'CREATE TABLE `items` (`id` int);\n'
}
mogwai() { echo "$*" >>"$CASE_ROOT/mutations"; return 0; }
delete_panel_db() { echo "delete_db $ACTUAL_DB" >>"$CASE_ROOT/mutations"; }
delete_panel_site() { echo delete_site >>"$CASE_ROOT/mutations"; }
make_backup() { BACKUP_DIR="$CASE_ROOT/backup"; mkdir "$BACKUP_DIR"; }
rsync() { "$PYTHON_EXE" "$FAKE_RSYNC" "$@"; }
find_php() { echo /selected/php82; }
prepare_wp_cli() { :; }
run_wp() {
    helper read wordpress "$STAGE" >"$RUN_DIR/actual-wp.json"
    [[ "$(field "$RUN_DIR/actual-wp.json" db)" == "$ACTUAL_DB" ]] || return 99
    echo 'wp new_database_only' >>"$CASE_ROOT/mutations"
}
eval "$(declare -f helper | sed '1s/helper/helper_original/')"
helper() {
    if [[ "${INJECT_FAILURE:-}" == config && "$1" == rewrite ]]; then return 42; fi
    helper_original "$@"
}
main --force ${DRY_OPTION:-} old.example new.example
'''
        env = os.environ.copy()
        env.update(SCRIPT=SCRIPT.as_posix(), PYTHON_EXE=Path(sys.executable).as_posix(), CASE_ROOT=root.as_posix(), PYTHONUTF8='1', PYTHONIOENCODING='utf-8',
                   FAKE_RSYNC=(Path(__file__).parent / 'fake_rsync.py').as_posix(), INJECT_FAILURE=failure,
                   DRY_OPTION='--dry-run' if dry_run else '')
        result = subprocess.run([BASH, '-c', code], env=env, text=True, encoding='utf-8', capture_output=True)
        snapshot = lambda p: {str(f.relative_to(p)): f.read_bytes() for f in p.rglob('*') if f.is_file()}
        self.assertEqual(snapshot(source), original_source, result.stderr)
        return root, target, original_target, snapshot, result

    def test_existing_site_success_replaces_hidden_files_keeps_backup(self):
        root, target, original, snapshot, result = self.execute_case()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(snapshot(root / 'backup/files'), original)
        self.assertFalse((target / '.user.ini').exists())
        self.assertEqual((target / '.htaccess').read_text(), 'new rules')
        self.assertNotEqual(H.read_cms('dle', target)['db'], 'source_db')
        self.assertNotIn('delete_db', (root / 'mutations').read_text())
        self.assertIn('Сертификат НЕ запрашивался', result.stdout)

    def test_dry_run_never_calls_mutations(self):
        root, target, original, snapshot, result = self.execute_case(dry_run=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(snapshot(target), original)
        self.assertFalse((root / 'mutations').exists())
        self.assertFalse((root / 'backup').exists())

    def test_partial_commit_restores_original_files(self):
        root, target, original, snapshot, result = self.execute_case(failure='commit')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(snapshot(target), original, result.stdout + result.stderr)
        self.assertIn('delete_db ', (root / 'mutations').read_text())
        self.assertNotIn('delete_site', (root / 'mutations').read_text())

    def test_config_error_stops_before_wp_and_live_changes(self):
        root, target, original, snapshot, result = self.execute_case(failure='config', cms='wordpress')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(snapshot(target), original)
        self.assertNotIn('wp ', (root / 'mutations').read_text())
        self.assertIn('delete_db ', (root / 'mutations').read_text())

    def test_wp_only_runs_against_verified_new_database(self):
        root, target, original, snapshot, result = self.execute_case(cms='wordpress')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((root / 'mutations').read_text().count('wp new_database_only'), 2)


if __name__ == '__main__':
    unittest.main()
