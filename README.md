# PostgreSQL Backup & Restore Manager (pg-managex)

A comprehensive bash script for managing PostgreSQL databases with advanced backup, restore, and user management capabilities.

## 🚀 Features

- **Complete Database Backup** - Full database backup with all permissions and ownership
- **Smart Restore** - Restore databases with proper user and permission recreation
- **Advanced User Management** - Remove users with dependency cleanup
- **Cross-Platform Support** - Works on Ubuntu, Debian, CentOS, RHEL, Arch Linux
- **Auto-Detection** - Automatically detects PostgreSQL instances
- **Permission Handling** - Preserves all table, schema, and database permissions
- **Error Recovery** - Handles shared dependencies and cleanup automatically

## 📋 Requirements

- PostgreSQL server running
- PostgreSQL client tools (`psql`, `pg_dump`, `pg_dumpall`)
- Bash shell
- Superuser access to PostgreSQL

## 🛠️ Installation

### 1. Clone the repository
```bash
git clone https://github.com/0xamirreza/pg-managex.git
cd pg-managex
```

### 2. Make the script executable
```bash
chmod +x main.sh
```

## 🎯 Usage

### Run the script
```bash
./main.sh
```

### Main Menu Options

1. **Backup DB** - Create comprehensive backups with permissions
2. **Restore DB** - Restore databases from backup files
3. **Connect DB** - Connect to databases via psql
4. **Remove DB** - Remove databases and users (with dependency cleanup)
5. **Change PostgreSQL Connection** - Switch between PostgreSQL instances

## 📁 Backup Features

### What's Included in Backups:
- ✅ Database structure and data
- ✅ All user permissions (GRANT/REVOKE statements)
- ✅ Table, sequence, and function ownership
- ✅ Schema ownership
- ✅ Role definitions and memberships
- ✅ Complete permission hierarchy

### Backup Files:
- **Location**: `~/.pgbkre/` or `/root/.pgbkre/`
- **Format**: `{database}_{owner}_{timestamp}_complete.sql`
- **Metadata**: Includes database info, owner, timestamp, and connection details

## 🔄 Restore Process

The restore process:
1. Creates the database owner (if not exists)
2. Restores role definitions and permissions
3. Drops and recreates the database
4. Restores all tables, sequences, and data
5. Restores complete ownership and permissions
6. Handles conflicts automatically

## 🗑️ Advanced User Removal

When removing databases, the script:
1. Terminates active connections
2. Drops the database
3. Checks for user dependencies
4. Cleans up shared dependencies automatically
5. Removes the user completely
6. Handles edge cases and conflicts

## 🌍 Cross-Platform Support

### Supported Systems:
- **Ubuntu/Debian** (with `pg_lsclusters` detection)
- **CentOS/RHEL/Fedora**
- **Arch Linux**
- **Any Linux with PostgreSQL**

### PostgreSQL Versions:
- PostgreSQL 9.x and newer
- All modern versions (10, 11, 12, 13, 14, 15, 16)

## 🔧 Configuration

### Environment Variables:
```bash
export PGPASSWORD='your_password'  # Optional: avoid password prompts
```

### Connection Settings:
- **Host**: localhost (default)
- **Port**: 5432 (default)
- **User**: postgres (default)
- **Auto-detection**: Automatically detects running instances

## 🔒 Security Notes

- Script requires superuser access to PostgreSQL
- Backups contain sensitive data - secure backup files
- Use environment variables for passwords when possible
- Script excludes system catalogs to prevent conflicts

## 🤝 Contributing

Contributions are welcome! Please feel free to submit issues and pull requests.

## 📄 License

This project is open source. Feel free to use and modify as needed.

## 👤 Author

**0xamirreza** - [GitHub Profile](https://github.com/0xamirreza)

---

**Enjoy managing your PostgreSQL databases!** 🚀
