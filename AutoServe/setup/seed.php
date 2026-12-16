<?php
require_once __DIR__ . '/../config/database.php';

$staff = [
    [
        'Shop Manager',
        'Manager@gmail.com',
        's12345678',
        'MANAGER',
        '09170000001',
        'manager@autoserve.test'
    ],
    [
        'Juan Mechanic',
        'Mechanic@gmail.com',
        's12345678',
        'MECHANIC',
        '09170000002',
        'mechanic@autoserve.test'
    ]
];

foreach ($staff as $person) {
    [$name, $email, $password, $role, $phone, $oldEmail] = $person;

    $passwordHash = password_hash($password, PASSWORD_DEFAULT);

    $update = $pdo->prepare(
        "UPDATE `Mechanic`
         SET full_name = ?, email = ?, password_hash = ?, role = ?, phone = ?
         WHERE email = ? OR email = ?"
    );

    $update->execute([
        $name,
        $email,
        $passwordHash,
        $role,
        $phone,
        $oldEmail,
        $email
    ]);

    if ($update->rowCount() === 0) {
        $insert = $pdo->prepare(
            "INSERT INTO `Mechanic`
             (full_name, email, password_hash, role, phone)
             VALUES (?, ?, ?, ?, ?)"
        );

        $insert->execute([
            $name,
            $email,
            $passwordHash,
            $role,
            $phone
        ]);
    }
}

echo "Demo staff accounts are ready.<br>";
echo "Manager: Manager@gmail.com / s12345678<br>";
echo "Mechanic: Mechanic@gmail.com / s12345678<br>";
?>
