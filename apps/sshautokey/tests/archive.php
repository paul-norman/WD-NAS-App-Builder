<?php
declare(strict_types=1);
require __DIR__ . '/../app/lib/archive.php';
function entry(string $name, string $data = '', string $type = '0'): string {
    $h = str_repeat("\0", 512);
    foreach ([0=>$name,100=>"0000600\0",108=>"0000000\0",116=>"0000000\0",124=>sprintf("%011o", strlen($data))."\0",136=>"00000000000\0",148=>str_repeat(' ',8),156=>$type,257=>"ustar\0",263=>'00'] as $offset=>$value) {
        $h = substr_replace($h,$value,$offset,strlen($value));
    }
    $h = substr_replace($h,sprintf("%06o",array_sum(unpack('C*',$h)))."\0 ",148,8);
    return $h . str_pad($data,(int)(ceil(strlen($data)/512)*512),"\0");
}
$end = str_repeat("\0",1024);
$valid = entry('.ssh/authorized_keys','test') . $end;
$gzip = gzencode($valid);
$cases = [
    'valid'=>[$gzip,true],
    'plain TAR'=>[$valid,false],
    'outside SSH'=>[gzencode(entry('etc/passwd','test').$end),false],
    'traversal'=>[gzencode(entry('.ssh/../test','test').$end),false],
    'symlink'=>[gzencode(entry('.ssh/link','','2').$end),false],
    'hardlink'=>[gzencode(entry('.ssh/link','','1').$end),false],
    'duplicate'=>[gzencode(entry('.ssh/key','a').entry('.ssh/key','b').$end),false],
    'empty'=>[gzencode($end),false],
    'compressed oversized'=>[gzencode(entry('.ssh/key',random_bytes(600*1024)).$end),false],
    'decompressed oversized'=>[gzencode(entry('.ssh/key',str_repeat('a',2*1024*1024)).$end),false],
    'truncated gzip'=>[substr($gzip,0,-8),false],
    'corrupt gzip CRC'=>[substr_replace($gzip,chr(ord($gzip[strlen($gzip)-8])^255),-8,1),false],
];
$failed = 0;
$tmp = tempnam(sys_get_temp_dir(),'sak-test-');
try {
    foreach ($cases as $name=>[$bytes,$expected]) {
        file_put_contents($tmp,$bytes);
        clearstatcache(true,$tmp);
        try { readSshArchive($tmp); $actual = true; }
        catch (Throwable $e) { $actual = false; }
        $pass = $actual === $expected;
        echo ($pass?'PASS':'FAIL').' '.$name.PHP_EOL;
        if (!$pass) $failed++;
    }
} finally { unlink($tmp); }
exit($failed ? 1 : 0);
