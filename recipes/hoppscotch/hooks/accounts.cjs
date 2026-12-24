// Sets up who can use Hoppscotch, in its database - run in its container by configure.sh, with the settings as JSON on
// its input (never on a command line):
//
//  - the first account, the admin's (ADMIN_EMAIL): Hoppscotch makes whoever signs in first the admin. Its
//    dashboard's first page is skipped: sharing statistics and the admin's address (a newsletter) are switched on there
//  - accounts by invitation only: Hoppscotch makes one for anybody who gives an email address. A rule in the database
//    refuses those who weren't invited (to Hoppscotch, in its admin dashboard, or to a workspace), however they sign in
//  - how it sends its emails (the sign-in links): MAIL_FROM and SMTP_*, if SMTP_HOST is given
//
// Then it checks that the mail server answers. Running it again is safe. Exits with 1 if something couldn't be set,
// 2 if only the mail server didn't answer.

const path             = '/dist/backend';
const { Client }       = require(`${path}/node_modules/pg`);
const nodemailer       = require(`${path}/node_modules/nodemailer`);
const { encrypt }      = require(`${path}/dist/src/utils.js`);
const { randomBytes }  = require('node:crypto');
const { readFileSync } = require('node:fs');

const INVITED_ONLY = `
    CREATE OR REPLACE FUNCTION nas_invited_only() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
        IF EXISTS (SELECT 1 FROM "InvitedUsers" WHERE lower("inviteeEmail") = lower(NEW.email))
            OR EXISTS (SELECT 1 FROM "TeamInvitation" WHERE lower("inviteeEmail") = lower(NEW.email)) THEN
            RETURN NEW;
        END IF;

        RAISE EXCEPTION 'Not invited to this Hoppscotch';
    END $$;
    CREATE OR REPLACE TRIGGER nas_invited_only BEFORE INSERT ON "User"
        FOR EACH ROW EXECUTE FUNCTION nas_invited_only();
`;

/**
 * Hoppscotch's settings for sending emails.
 *
 * @param {Object} given The recipe's settings
 *
 * @return {Object<string, string>} Its settings, by name
 */
function mailSettings(given) {
    return {
        MAILER_SMTP_ENABLE: 'true',
        MAILER_USE_CUSTOM_CONFIGS: 'true',
        MAILER_ADDRESS_FROM: given.MAIL_FROM,
        MAILER_SMTP_HOST: given.SMTP_HOST,
        MAILER_SMTP_PORT: given.SMTP_PORT,
        MAILER_SMTP_SECURE: String(given.SMTP_SECURITY === 'tls'),
        MAILER_SMTP_IGNORE_TLS: String(given.SMTP_SECURITY === 'none'),
        MAILER_TLS_REJECT_UNAUTHORIZED: 'true',
        MAILER_SMTP_AUTH_TYPE: 'login',
        MAILER_SMTP_USER: given.SMTP_USER || '',
        MAILER_SMTP_PASSWORD: given.SMTP_USER ? given.SMTP_PASSWORD || '' : ''
    };
}

/**
 * Saves some of Hoppscotch's settings (encrypted where Hoppscotch keeps them so).
 *
 * @param {Client}                 client   The database
 * @param {Object<string, string>} settings The settings, by name
 *
 * @return {Promise<void>} Done once saved
 */
async function saveSettings(client, settings) {
    for (const [name, value] of Object.entries(settings)) {
        const { rows } = await client.query('SELECT "isEncrypted" FROM "InfraConfig" WHERE name = $1', [name]);

        if (!rows.length) {
            throw new Error(`Hoppscotch has no setting ${name}`);
        }

        await client.query('UPDATE "InfraConfig" SET value = $2, "updatedOn" = now() WHERE name = $1',
            [name, rows[0].isEncrypted ? encrypt(value) : value]);
    }
}

/**
 * Checks that the mail server answers, and takes the login.
 *
 * @param {Object} given The recipe's settings
 *
 * @return {Promise<void>} Done if it does
 */
async function checkMail(given) {
    const transport = nodemailer.createTransport({
        host: given.SMTP_HOST,
        port: Number(given.SMTP_PORT),
        secure: given.SMTP_SECURITY === 'tls',
        ignoreTLS: given.SMTP_SECURITY === 'none',
        connectionTimeout: 15000,
        greetingTimeout: 15000,
        ...(given.SMTP_USER && { auth: { user: given.SMTP_USER, pass: given.SMTP_PASSWORD || '' } })
    });

    await transport.verify();
}

(async () => {
    const given  = JSON.parse(readFileSync(0, 'utf8'));
    const client = new Client({ connectionString: process.env.DATABASE_URL });

    await client.connect();

    try {
        await client.query('BEGIN');

        const { rows } = await client.query('SELECT count(*)::int AS count FROM "User"');

        if (rows[0].count === 0) {
            await client.query('DROP TRIGGER IF EXISTS nas_invited_only ON "User"');
            await client.query('INSERT INTO "User" (uid, email, "isAdmin") VALUES ($1, $2, true)',
                [`c${randomBytes(12).toString('hex')}`, given.ADMIN_EMAIL]);
            await saveSettings(client, { IS_FIRST_TIME_INFRA_SETUP: 'false' });
            console.log(`Made the admin's account: ${given.ADMIN_EMAIL}`);
        }

        await client.query(INVITED_ONLY);

        if (given.SMTP_HOST) {
            const { rows: found } = await client.query(
                'SELECT value FROM "InfraConfig" WHERE name = \'VITE_ALLOWED_AUTH_PROVIDERS\'');
            const providers = new Set((found[0]?.value || '').split(',').filter(Boolean)).add('EMAIL');

            await saveSettings(client, {
                ...mailSettings(given),
                VITE_ALLOWED_AUTH_PROVIDERS: [...providers].join(','),
                ONBOARDING_COMPLETED: 'true'
            });
            console.log(`Its emails go through ${given.SMTP_HOST}:${given.SMTP_PORT}`);
        }

        await client.query('COMMIT');
    } finally {
        await client.end();
    }

    if (given.SMTP_HOST) {
        try {
            await checkMail(given);
            console.log('The mail server answers');
        } catch (error) {
            console.log(`The mail server refused, or didn't answer: ${error.message}`);
            process.exitCode = 2;
        }
    }
})().catch((error) => {
    console.log(`Could not be set up: ${error.message}`);
    process.exit(1);
});
