#!/bin/bash

# PostgreSQL Backup & Restore Manager
# Author: 0xv
# Version: 1.0

# Color codes for better UI
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
MAGENTA='\033[0;35m'
CYAN='\033[0;36m'
NC='\033[0m' # No Color

# Configuration
BACKUP_DIR="/root/.pgbkre"
CONFIG_FILE="$BACKUP_DIR/.pg_config"
SELECTED_PG=""
PG_HOST=""
PG_PORT=""
PG_USER=""
MASTER_KEY_FILE="$BACKUP_DIR/.master_key"

# Password encryption/decryption functions
generate_master_key() {
    if [ ! -f "$MASTER_KEY_FILE" ]; then
        echo -e "${CYAN}Generating master encryption key...${NC}"
        # Generate a random 32-byte key and encode it in base64
        openssl rand -base64 32 > "$MASTER_KEY_FILE"
        chmod 600 "$MASTER_KEY_FILE"
        echo -e "${GREEN}✓ Master key generated successfully${NC}"
    fi
}

get_master_key() {
    if [ ! -f "$MASTER_KEY_FILE" ]; then
        echo -e "${RED}Master key not found! Please run backup first to generate it.${NC}"
        return 1
    fi
    cat "$MASTER_KEY_FILE"
}

encrypt_password() {
    local password="$1"
    local encrypted=$(echo -n "$password" | openssl enc -aes-256-cbc -base64 -pass file:"$MASTER_KEY_FILE" 2>/dev/null)
    echo "$encrypted"
}

decrypt_password() {
    local encrypted_password="$1"
    local decrypted=$(echo "$encrypted_password" | openssl enc -aes-256-cbc -base64 -d -pass file:"$MASTER_KEY_FILE" 2>/dev/null)
    echo "$decrypted"
}

# Function to backup user passwords
backup_user_passwords() {
    local db_name="$1"
    local password_file="$2"
    
    echo -e "${CYAN}Backing up user passwords (encrypted)...${NC}"
    
    # Get all users and their passwords (requires superuser privileges)
    local query="SELECT rolname, rolpassword FROM pg_authid WHERE rolpassword IS NOT NULL AND rolname NOT IN ('postgres');"
    
    echo "-- Encrypted User Passwords" > "$password_file"
    echo "-- WARNING: Keep this file secure!" >> "$password_file"
    echo "-- Database: $db_name" >> "$password_file"
    echo "-- Timestamp: $(date)" >> "$password_file"
    echo "" >> "$password_file"
    
    # Backup passwords for non-system users
    PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres -t -A -F"|" -c "$query" 2>/dev/null | while IFS='|' read -r username password_hash; do
        if [ ! -z "$username" ] && [ ! -z "$password_hash" ]; then
            # Encrypt the password hash
            encrypted_hash=$(encrypt_password "$password_hash")
            echo "INSERT INTO pg_authid (rolname, rolpassword) VALUES ('$username', '$encrypted_hash') ON CONFLICT (rolname) DO UPDATE SET rolpassword = EXCLUDED.rolpassword;" >> "$password_file"
        fi
    done
    
    echo "" >> "$password_file"
    echo "-- End of encrypted passwords" >> "$password_file"
}

# Function to restore user passwords
restore_user_passwords() {
    local password_file="$1"
    
    if [ ! -f "$password_file" ]; then
        echo -e "${YELLOW}No password file found, skipping password restoration${NC}"
        return 0
    fi
    
    echo -e "${CYAN}Restoring user passwords...${NC}"
    
    # Read and decrypt passwords
    while IFS='' read -r line; do
        if [[ "$line" =~ "INSERT INTO pg_authid" ]]; then
            # Extract username and encrypted hash from the INSERT statement
            username=$(echo "$line" | sed "s/.*VALUES ('\([^']*\)'.*/\1/")
            encrypted_hash=$(echo "$line" | sed "s/.*, '\([^']*\)'.*/\1/")
            
            # Decrypt the password hash
            decrypted_hash=$(decrypt_password "$encrypted_hash")
            
            if [ ! -z "$decrypted_hash" ]; then
                echo "Restoring password hash for user: $username"
                # Directly update the password hash in pg_authid
                PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres -c "UPDATE pg_authid SET rolpassword = '$decrypted_hash' WHERE rolname = '$username';" 2>/dev/null
                if [ $? -eq 0 ]; then
                    echo -e "${GREEN}✓ Password restored for user: $username${NC}"
                else
                    echo -e "${YELLOW}⚠ Failed to restore password for user: $username${NC}"
                fi
            fi
        fi
    done < "$password_file"
}

# Check for required tools
check_requirements() {
    local missing_tools=()
    
    # Check for psql
    if ! command -v psql &> /dev/null; then
        missing_tools+=("psql (PostgreSQL client)")
    fi
    
    # Check for pg_dump
    if ! command -v pg_dump &> /dev/null; then
        missing_tools+=("pg_dump")
    fi
    
    # Check for pg_dumpall
    if ! command -v pg_dumpall &> /dev/null; then
        missing_tools+=("pg_dumpall")
    fi
    
    # Check for openssl
    if ! command -v openssl &> /dev/null; then
        missing_tools+=("openssl (for password encryption)")
    fi
    
    if [ ${#missing_tools[@]} -gt 0 ]; then
        echo -e "${RED}Error: Missing required PostgreSQL tools:${NC}"
        for tool in "${missing_tools[@]}"; do
            echo -e "${RED}  - $tool${NC}"
        done
        echo -e "\n${YELLOW}Please install PostgreSQL client tools:${NC}"
        echo -e "${CYAN}  Ubuntu/Debian: sudo apt-get install postgresql-client${NC}"
        echo -e "${CYAN}  CentOS/RHEL: sudo yum install postgresql${NC}"
        echo -e "${CYAN}  Arch: sudo pacman -S postgresql${NC}"
        exit 1
    fi
}

# Create backup directory if it doesn't exist
create_backup_dir() {
    if [ ! -d "$BACKUP_DIR" ]; then
        mkdir -p "$BACKUP_DIR"
        echo -e "${GREEN}Created backup directory: $BACKUP_DIR${NC}"
    fi
}

# Function to detect PostgreSQL instances
detect_postgres() {
    echo -e "${CYAN}Detecting PostgreSQL instances...${NC}\n"

    local pg_instances=()
    local count=1

    # Check for running PostgreSQL processes
    if command -v pg_lsclusters &> /dev/null; then
        # Debian/Ubuntu systems
        while IFS= read -r line; do
            if [[ ! "$line" =~ ^Ver ]]; then
                version=$(echo "$line" | awk '{print $1}')
                cluster=$(echo "$line" | awk '{print $2}')
                port=$(echo "$line" | awk '{print $3}')
                status=$(echo "$line" | awk '{print $4}')
                if [ "$status" == "online" ]; then
                    pg_instances+=("PostgreSQL $version/$cluster (Port: $port)")
                fi
            fi
        done < <(pg_lsclusters)
    fi
    
    # Check standard ports using multiple methods
    for port in 5432 5433 5434; do
        port_found=false
        
        # Method 1: netstat
        if netstat -tuln 2>/dev/null | grep -q ":$port "; then
            pg_instances+=("PostgreSQL on port $port")
            port_found=true
        fi
        
        # Method 2: ss (if netstat didn't find it)
        if [ "$port_found" = false ] && ss -tuln 2>/dev/null | grep -q ":$port "; then
            pg_instances+=("PostgreSQL on port $port")
            port_found=true
        fi
        
        # Method 3: lsof (if available)
        if [ "$port_found" = false ] && command -v lsof &> /dev/null; then
            if lsof -i :$port 2>/dev/null | grep -q LISTEN; then
                pg_instances+=("PostgreSQL on port $port")
                port_found=true
            fi
        fi
        
        # Method 4: Check if PostgreSQL process is running
        if [ "$port_found" = false ] && pgrep -f "postgres.*-D" >/dev/null 2>&1; then
            # If we found postgres process but no port detection, assume default port
            if [ "$port" = "5432" ]; then
                pg_instances+=("PostgreSQL on port $port (detected via process)")
            fi
        fi
    done

    # If no instances found, add manual option
    if [ ${#pg_instances[@]} -eq 0 ]; then
        echo -e "${YELLOW}No running PostgreSQL instances detected.${NC}"
        echo -e "${CYAN}Debug info:${NC}"
        echo -e "${CYAN}  - pg_lsclusters: $(command -v pg_lsclusters 2>/dev/null || echo 'not found')${NC}"
        echo -e "${CYAN}  - netstat: $(command -v netstat 2>/dev/null || echo 'not found')${NC}"
        echo -e "${CYAN}  - ss: $(command -v ss 2>/dev/null || echo 'not found')${NC}"
        echo -e "${CYAN}  - lsof: $(command -v lsof 2>/dev/null || echo 'not found')${NC}"
        echo -e "${CYAN}  - PostgreSQL process: $(pgrep -f 'postgres.*-D' 2>/dev/null || echo 'not found')${NC}"
        pg_instances+=("Manual PostgreSQL connection")
    fi

    # Display instances
    echo -e "${BLUE}Available PostgreSQL instances:${NC}"
    for instance in "${pg_instances[@]}"; do
        echo "$count. $instance"
        ((count++))
    done
    echo "$count. Manual connection"
    echo "0. Exit"

    echo -n -e "\n${CYAN}Select PostgreSQL instance: ${NC}"
    read choice

    # Validate input
    if ! [[ "$choice" =~ ^[0-9]+$ ]]; then
        echo -e "${RED}Invalid input! Please enter a number.${NC}"
        sleep 2
        return 1
    fi

    if [ "$choice" == "0" ]; then
        echo -e "${YELLOW}Exiting...${NC}"
        exit 0
    elif [ "$choice" == "$count" ] || [ "$choice" -gt ${#pg_instances[@]} ]; then
        # Manual connection
        setup_manual_connection
    else
        # Extract port from selected instance
        selected="${pg_instances[$((choice-1))]}"
        if [[ "$selected" =~ Port:\ ([0-9]+) ]]; then
            PG_PORT="${BASH_REMATCH[1]}"
        else
            PG_PORT="5432"
        fi
        PG_HOST="localhost"

        echo -n -e "${CYAN}Enter PostgreSQL superuser (default: postgres): ${NC}"
        read pg_user
        PG_USER=${pg_user:-postgres}

        save_connection
    fi
}

# Manual connection setup
setup_manual_connection() {
    echo -e "\n${CYAN}Manual PostgreSQL Connection Setup${NC}"

    echo -n -e "${CYAN}Enter PostgreSQL host (default: localhost): ${NC}"
    read host
    PG_HOST=${host:-localhost}

    echo -n -e "${CYAN}Enter PostgreSQL port (default: 5432): ${NC}"
    read port
    PG_PORT=${port:-5432}

    echo -n -e "${CYAN}Enter PostgreSQL superuser (default: postgres): ${NC}"
    read user
    PG_USER=${user:-postgres}

    save_connection
}

# Save connection details
save_connection() {
    echo "PG_HOST=$PG_HOST" > "$CONFIG_FILE"
    echo "PG_PORT=$PG_PORT" >> "$CONFIG_FILE"
    echo "PG_USER=$PG_USER" >> "$CONFIG_FILE"

    echo -e "${GREEN}Connection saved!${NC}"
}

# Load saved connection
load_connection() {
    if [ -f "$CONFIG_FILE" ]; then
        source "$CONFIG_FILE"
        return 0
    else
        return 1
    fi
}

# Test PostgreSQL connection
test_connection() {
    echo -e "${CYAN}Testing connection to $PG_HOST:$PG_PORT as $PG_USER...${NC}"
    
    # Check if psql command exists
    if ! command -v psql &> /dev/null; then
        echo -e "${RED}Error: psql command not found. Please install PostgreSQL client tools.${NC}"
        return 1
    fi
    
    # Test connection with better error reporting
    local connection_output
    connection_output=$(PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres -c '\q' 2>&1)
    local exit_code=$?
    
    if [ $exit_code -eq 0 ]; then
        echo -e "${GREEN}✓ Connection successful!${NC}"
        return 0
    else
        echo -e "${RED}✗ Connection failed!${NC}"
        echo -e "${YELLOW}Error details:${NC}"
        echo -e "${YELLOW}  $connection_output${NC}"
        echo -e "${CYAN}Common solutions:${NC}"
        echo -e "${CYAN}  1. Check if PostgreSQL is running: systemctl status postgresql${NC}"
        echo -e "${CYAN}  2. Set password: export PGPASSWORD='your_password'${NC}"
        echo -e "${CYAN}  3. Check host/port: $PG_HOST:$PG_PORT${NC}"
        echo -e "${CYAN}  4. Verify user exists: $PG_USER${NC}"
        return 1
    fi
}

# Main menu
show_main_menu() {
    clear
    echo -e "${MAGENTA}========================================${NC}"
    echo -e "${MAGENTA}   PostgreSQL Backup & Restore Manager  ${NC}"
    echo -e "${MAGENTA}========================================${NC}"
    echo -e "${GREEN}Connected to: $PG_HOST:$PG_PORT as $PG_USER${NC}\n"

    echo -e "${BLUE}Options:${NC}"
    echo "1) Backup DB (Choose: Migrate or Content)"
    echo "2) Restore DB (Choose: Migrate or Content)"
    echo "3) Connect DB"
    echo "4) Remove DB"
    echo "5) Change PostgreSQL Connection"
    echo "0) Exit"

    echo -n -e "\n${CYAN}Select option: ${NC}"
    read option

    # Validate input
    if ! [[ "$option" =~ ^[0-9]+$ ]]; then
        echo -e "${RED}Invalid input! Please enter a number.${NC}"
        sleep 2
        return 1
    fi

    case $option in
        1) backup_type_selection ;;
        2) restore_type_selection ;;
        3) connect_database ;;
        4) remove_database ;;
        5) detect_postgres ;;
        0) echo -e "${YELLOW}Goodbye!${NC}"; exit 0 ;;
        *) echo -e "${RED}Invalid option! Please select 0-5.${NC}"; sleep 2; return 1 ;;
    esac
}

# List databases with their owners
list_databases_with_owners() {
    local query="SELECT d.datname, u.usename as owner
                 FROM pg_database d
                 JOIN pg_user u ON d.datdba = u.usesysid
                 WHERE d.datname NOT IN ('template0', 'template1')
                 ORDER BY d.datname;"

    PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres -t -A -F"|" -c "$query" 2>/dev/null
}

# Backup type selection function
backup_type_selection() {
    clear
    echo -e "${MAGENTA}=== Backup Type Selection ===${NC}\n"
    
    echo -e "${BLUE}Choose backup type:${NC}"
    echo "1) 🔄 Migrate (Complete backup with users, passwords, and data)"
    echo "2) 📊 Content (Data-only backup - no structure or users)"
    echo "0) Back to main menu"
    
    echo -n -e "\n${CYAN}Select backup type: ${NC}"
    read choice
    
    # Validate input
    if ! [[ "$choice" =~ ^[0-9]+$ ]]; then
        echo -e "${RED}Invalid input! Please enter a number.${NC}"
        sleep 2
        return 1
    fi
    
    case $choice in
        1) backup_database ;;
        2) backup_database_content ;;
        0) show_main_menu ;;
        *) echo -e "${RED}Invalid option! Please select 0-2.${NC}"; sleep 2; backup_type_selection ;;
    esac
}

# Backup database function (Complete Migration)
backup_database() {
    clear
    echo -e "${MAGENTA}=== Backup Database ===${NC}\n"

    echo -e "${CYAN}Fetching databases and their owners...${NC}\n"

    # List databases
    databases=()
    owners=()
    count=1

    while IFS='|' read -r db owner; do
        if [ ! -z "$db" ]; then
            databases+=("$db")
            owners+=("$owner")
            echo "$count) Database: $db | Owner: $owner"
            ((count++))
        fi
    done < <(list_databases_with_owners)

    if [ ${#databases[@]} -eq 0 ]; then
        echo -e "${RED}No databases found!${NC}"
        read -p "Press Enter to continue..."
        return 1
    fi

    echo "0) Back to main menu"

    echo -n -e "\n${CYAN}Select database to backup: ${NC}"
    read choice

    # Validate input
    if ! [[ "$choice" =~ ^[0-9]+$ ]]; then
        echo -e "${RED}Invalid input! Please enter a number.${NC}"
        sleep 2
        return 1
    fi

    if [ "$choice" == "0" ]; then
        return 0
    fi

    if [ "$choice" -gt 0 ] && [ "$choice" -le ${#databases[@]} ]; then
        db_name="${databases[$((choice-1))]}"
        db_owner="${owners[$((choice-1))]}"

        echo -e "\n${YELLOW}Backing up database: $db_name (Owner: $db_owner)${NC}"

        # Create timestamp for backup file
        timestamp=$(date +"%Y%m%d_%H%M%S")
        backup_file="$BACKUP_DIR/${db_name}_${db_owner}_${timestamp}.sql"
        metadata_file="$BACKUP_DIR/${db_name}_${db_owner}_${timestamp}.meta"
        password_file="$BACKUP_DIR/${db_name}_${db_owner}_${timestamp}_passwords.sql"

        # Save metadata
        echo "DATABASE=$db_name" > "$metadata_file"
        echo "OWNER=$db_owner" >> "$metadata_file"
        echo "TIMESTAMP=$timestamp" >> "$metadata_file"
        echo "HOST=$PG_HOST" >> "$metadata_file"
        echo "PORT=$PG_PORT" >> "$metadata_file"
        
        # Generate master key if not exists
        generate_master_key

        # Perform full backup with all privileges, schemas, and data
        echo -e "${CYAN}Creating comprehensive backup with permissions...${NC}"

        # Backup user passwords (encrypted)
        backup_user_passwords "$db_name" "$password_file"
        
        # Backup globals (roles and their privileges) - only non-system roles
        globals_file="$BACKUP_DIR/${db_name}_${db_owner}_${timestamp}_globals.sql"
        PGPASSWORD="${PGPASSWORD:-}" pg_dumpall -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" \
            --globals-only --no-role-passwords 2>/dev/null | \
            grep -v "CREATE ROLE postgres" | \
            grep -v "ALTER ROLE postgres" | \
            grep -v "CREATE ROLE $db_owner" | \
            grep -v "ALTER ROLE $db_owner" > "$globals_file"

        # Backup the database with all objects and privileges
        PGPASSWORD="${PGPASSWORD:-}" pg_dump -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" \
            -d "$db_name" \
            --verbose \
            --clean \
            --if-exists \
            --no-owner \
            --encoding=UTF8 \
            --format=plain \
            --no-tablespaces \
            --exclude-schema='information_schema' \
            --exclude-schema='pg_catalog' \
            > "$backup_file" 2>/dev/null

        # Create a combined backup file
        combined_file="$BACKUP_DIR/${db_name}_${db_owner}_${timestamp}_complete.sql"

        echo "-- Complete PostgreSQL Backup" > "$combined_file"
        echo "-- Database: $db_name" >> "$combined_file"
        echo "-- Owner: $db_owner" >> "$combined_file"
        echo "-- Timestamp: $timestamp" >> "$combined_file"
        echo "-- Note: System catalogs excluded to prevent conflicts" >> "$combined_file"
        echo "" >> "$combined_file"

        # Add role creation (if not postgres) - only if not already in globals
        if [ "$db_owner" != "postgres" ]; then
            echo "-- Create database owner if not exists" >> "$combined_file"
            echo "DO \$\$" >> "$combined_file"
            echo "BEGIN" >> "$combined_file"
            echo "   IF NOT EXISTS (SELECT FROM pg_user WHERE usename = '$db_owner') THEN" >> "$combined_file"
            echo "      CREATE USER \"$db_owner\";" >> "$combined_file"
            echo "   END IF;" >> "$combined_file"
            echo "END\$\$;" >> "$combined_file"
            echo "" >> "$combined_file"
        fi

        # Add other roles from globals
        echo "-- Roles and Permissions" >> "$combined_file"
        if [ -s "$globals_file" ]; then
            cat "$globals_file" >> "$combined_file"
        fi
        echo "" >> "$combined_file"

        # Add database recreation with owner
        echo "-- Database Creation" >> "$combined_file"
        echo "DROP DATABASE IF EXISTS \"$db_name\";" >> "$combined_file"
        echo "CREATE DATABASE \"$db_name\" WITH OWNER = \"$db_owner\" ENCODING = 'UTF8';" >> "$combined_file"
        echo "\\c \"$db_name\"" >> "$combined_file"
        echo "" >> "$combined_file"

        # Add database content
        echo "-- Database Content" >> "$combined_file"
        cat "$backup_file" >> "$combined_file"

        # Add ownership and privileges restoration
        echo "" >> "$combined_file"
        echo "-- Restore ownership and privileges" >> "$combined_file"
        echo "ALTER DATABASE \"$db_name\" OWNER TO \"$db_owner\";" >> "$combined_file"

        # Get and add schema ownership
        schemas=$(PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$db_name" -t -A -c \
            "SELECT nspname FROM pg_namespace WHERE nspname NOT IN ('pg_catalog', 'information_schema', 'pg_toast') AND nspname NOT LIKE 'pg_%';" 2>/dev/null)

        for schema in $schemas; do
            echo "ALTER SCHEMA \"$schema\" OWNER TO \"$db_owner\";" >> "$combined_file"
        done

        # Add table and object ownership restoration
        echo "" >> "$combined_file"
        echo "-- Restore table and object ownership" >> "$combined_file"
        
        # Get all user tables and set ownership
        tables=$(PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$db_name" -t -A -c \
            "SELECT schemaname||'.'||tablename FROM pg_tables WHERE schemaname NOT IN ('pg_catalog', 'information_schema', 'pg_toast');" 2>/dev/null)
        
        for table in $tables; do
            echo "ALTER TABLE $table OWNER TO \"$db_owner\";" >> "$combined_file"
        done

        # Get all sequences and set ownership
        sequences=$(PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$db_name" -t -A -c \
            "SELECT schemaname||'.'||sequencename FROM pg_sequences WHERE schemaname NOT IN ('pg_catalog', 'information_schema', 'pg_toast');" 2>/dev/null)
        
        for sequence in $sequences; do
            echo "ALTER SEQUENCE $sequence OWNER TO \"$db_owner\";" >> "$combined_file"
        done

        # Get all functions and set ownership
        functions=$(PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$db_name" -t -A -c \
            "SELECT n.nspname||'.'||p.proname||'('||pg_get_function_arguments(p.oid)||')' FROM pg_proc p JOIN pg_namespace n ON p.pronamespace = n.oid WHERE n.nspname NOT IN ('pg_catalog', 'information_schema', 'pg_toast');" 2>/dev/null)
        
        for function in $functions; do
            echo "ALTER FUNCTION $function OWNER TO \"$db_owner\";" >> "$combined_file"
        done

        # Clean up temporary files
        rm -f "$globals_file" "$backup_file"

        if [ -f "$combined_file" ]; then
            echo -e "${GREEN}✓ Backup completed successfully!${NC}"
            echo -e "${GREEN}  Database file: $combined_file${NC}"
            echo -e "${GREEN}  Password file: $password_file${NC}"
            echo -e "${GREEN}  Database size: $(du -h "$combined_file" | cut -f1)${NC}"
            if [ -f "$password_file" ]; then
                echo -e "${GREEN}  Password file size: $(du -h "$password_file" | cut -f1)${NC}"
            fi
            echo -e "${CYAN}  Master key: $MASTER_KEY_FILE${NC}"
            echo -e "${YELLOW}  ⚠️  Keep master key and password files secure!${NC}"
        else
            echo -e "${RED}✗ Backup failed!${NC}"
        fi
    else
        echo -e "${RED}Invalid selection!${NC}"
    fi

    read -p "Press Enter to continue..."
}

# Content-only backup function
backup_database_content() {
    clear
    echo -e "${MAGENTA}=== Content-Only Backup ===${NC}\n"

    echo -e "${CYAN}Fetching databases and their owners...${NC}\n"

    # List databases
    databases=()
    owners=()
    count=1

    while IFS='|' read -r db owner; do
        if [ ! -z "$db" ]; then
            databases+=("$db")
            owners+=("$owner")
            echo "$count) Database: $db | Owner: $owner"
            ((count++))
        fi
    done < <(list_databases_with_owners)

    if [ ${#databases[@]} -eq 0 ]; then
        echo -e "${RED}No databases found!${NC}"
        read -p "Press Enter to continue..."
        return 1
    fi

    echo "0) Back to main menu"

    echo -n -e "\n${CYAN}Select database to backup content: ${NC}"
    read choice

    # Validate input
    if ! [[ "$choice" =~ ^[0-9]+$ ]]; then
        echo -e "${RED}Invalid input! Please enter a number.${NC}"
        sleep 2
        return 1
    fi

    if [ "$choice" == "0" ]; then
        return 0
    fi

    if [ "$choice" -gt 0 ] && [ "$choice" -le ${#databases[@]} ]; then
        db_name="${databases[$((choice-1))]}"
        db_owner="${owners[$((choice-1))]}"

        echo -e "\n${YELLOW}Backing up content from database: $db_name (Owner: $db_owner)${NC}"

        # Create timestamp for backup file
        timestamp=$(date +"%Y%m%d_%H%M%S")
        content_backup_file="$BACKUP_DIR/${db_name}_${db_owner}_${timestamp}_CONTENT.sql"
        metadata_file="$BACKUP_DIR/${db_name}_${db_owner}_${timestamp}_CONTENT.meta"

        # Save metadata
        echo "DATABASE=$db_name" > "$metadata_file"
        echo "OWNER=$db_owner" >> "$metadata_file"
        echo "TIMESTAMP=$timestamp" >> "$metadata_file"
        echo "HOST=$PG_HOST" >> "$metadata_file"
        echo "PORT=$PG_PORT" >> "$metadata_file"
        echo "BACKUP_TYPE=CONTENT_ONLY" >> "$metadata_file"

        # Perform content-only backup
        echo -e "${CYAN}Creating content-only backup (data only)...${NC}"

        # Create content backup file with header
        echo "-- PostgreSQL Content-Only Backup" > "$content_backup_file"
        echo "-- Database: $db_name" >> "$content_backup_file"
        echo "-- Owner: $db_owner" >> "$content_backup_file"
        echo "-- Timestamp: $timestamp" >> "$content_backup_file"
        echo "-- Note: This backup contains ONLY data (INSERT statements)" >> "$content_backup_file"
        echo "-- Database structure must exist before restore" >> "$content_backup_file"
        echo "" >> "$content_backup_file"

        # Backup only the data using pg_dump with --data-only
        PGPASSWORD="${PGPASSWORD:-}" pg_dump -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" \
            -d "$db_name" \
            --data-only \
            --inserts \
            --column-inserts \
            --exclude-schema='information_schema' \
            --exclude-schema='pg_catalog' \
            >> "$content_backup_file" 2>/dev/null

        if [ -f "$content_backup_file" ]; then
            echo -e "${GREEN}✓ Content backup completed successfully!${NC}"
            echo -e "${GREEN}  File: $content_backup_file${NC}"
            echo -e "${GREEN}  Size: $(du -h "$content_backup_file" | cut -f1)${NC}"
            echo -e "${CYAN}  Note: This backup contains only data, no structure or users${NC}"
        else
            echo -e "${RED}✗ Content backup failed!${NC}"
        fi
    else
        echo -e "${RED}Invalid selection!${NC}"
    fi

    read -p "Press Enter to continue..."
}

# Restore type selection function
restore_type_selection() {
    clear
    echo -e "${MAGENTA}=== Restore Type Selection ===${NC}\n"
    
    echo -e "${BLUE}Choose restore type:${NC}"
    echo "1) 🔄 Migrate (Complete restore with users, passwords, and data)"
    echo "2) 📊 Content (Data-only restore - requires existing database structure)"
    echo "0) Back to main menu"
    
    echo -n -e "\n${CYAN}Select restore type: ${NC}"
    read choice
    
    # Validate input
    if ! [[ "$choice" =~ ^[0-9]+$ ]]; then
        echo -e "${RED}Invalid input! Please enter a number.${NC}"
        sleep 2
        return 1
    fi
    
    case $choice in
        1) restore_database ;;
        2) restore_database_content ;;
        0) show_main_menu ;;
        *) echo -e "${RED}Invalid option! Please select 0-2.${NC}"; sleep 2; restore_type_selection ;;
    esac
}

# Restore database function (Complete Migration)
restore_database() {
    clear
    echo -e "${MAGENTA}=== Restore Database ===${NC}\n"

    # List backup files
    backups=()
    count=1

    echo -e "${CYAN}Available backup files:${NC}\n"

    for file in "$BACKUP_DIR"/*_complete.sql; do
        if [ -f "$file" ]; then
            filename=$(basename "$file")
            size=$(du -h "$file" | cut -f1)
            backups+=("$file")

            # Extract info from filename
            IFS='_' read -r db owner date time rest <<< "$filename"
            
            # Check if password file exists
            password_file="$BACKUP_DIR/${db}_${owner}_${date}_${time}_passwords.sql"
            password_status=""
            if [ -f "$password_file" ]; then
                password_status=" (with encrypted passwords)"
            fi

            echo "$count) $db (Owner: $owner)$password_status"
            echo "   Date: $date $time | Size: $size"
            ((count++))
        fi
    done

    if [ ${#backups[@]} -eq 0 ]; then
        echo -e "${RED}No backup files found in $BACKUP_DIR${NC}"
        read -p "Press Enter to continue..."
        return 1
    fi

    echo "0) Back to main menu"

    echo -n -e "\n${CYAN}Select backup to restore: ${NC}"
    read choice

    # Validate input
    if ! [[ "$choice" =~ ^[0-9]+$ ]]; then
        echo -e "${RED}Invalid input! Please enter a number.${NC}"
        sleep 2
        return 1
    fi

    if [ "$choice" == "0" ]; then
        return 0
    fi

    if [ "$choice" -gt 0 ] && [ "$choice" -le ${#backups[@]} ]; then
        backup_file="${backups[$((choice-1))]}"
        
        # Extract database info for password file
        filename=$(basename "$backup_file")
        IFS='_' read -r db owner date time rest <<< "$filename"
        password_file="$BACKUP_DIR/${db}_${owner}_${date}_${time}_passwords.sql"

        echo -e "\n${YELLOW}Selected: $(basename "$backup_file")${NC}"
        if [ -f "$password_file" ]; then
            echo -e "${CYAN}Password file found: $(basename "$password_file")${NC}"
        fi
        echo -e "${RED}WARNING: This will restore the entire database and may overwrite existing data!${NC}"
        echo -n -e "${CYAN}Are you sure? (yes/no): ${NC}"
        read confirm

        if [ "$confirm" == "yes" ]; then
            echo -e "\n${CYAN}Restoring database...${NC}"

            # Execute the restore
            PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" \
                -d postgres -f "$backup_file" 2>&1 | \
                grep -v "NOTICE:" | grep -v "WARNING: no privileges"

            if [ ${PIPESTATUS[0]} -eq 0 ]; then
                echo -e "\n${GREEN}✓ Database restored successfully!${NC}"
                
                # Restore passwords if password file exists
                if [ -f "$password_file" ]; then
                    echo -e "\n${CYAN}Restoring encrypted passwords...${NC}"
                    restore_user_passwords "$password_file"
                else
                    echo -e "${YELLOW}No password file found, passwords will need to be set manually${NC}"
                fi
            else
                echo -e "\n${RED}✗ Restore completed with some errors.${NC}"
                echo -e "${YELLOW}Note: Some warnings are normal if roles already exist.${NC}"
            fi
        else
            echo -e "${YELLOW}Restore cancelled.${NC}"
        fi
    else
        echo -e "${RED}Invalid selection!${NC}"
    fi

    read -p "Press Enter to continue..."
}

# Content-only restore function
restore_database_content() {
    clear
    echo -e "${MAGENTA}=== Content-Only Restore ===${NC}\n"

    # List content backup files
    backups=()
    count=1

    echo -e "${CYAN}Available content backup files:${NC}\n"

    for file in "$BACKUP_DIR"/*_CONTENT.sql; do
        if [ -f "$file" ]; then
            filename=$(basename "$file")
            size=$(du -h "$file" | cut -f1)
            backups+=("$file")

            # Extract info from filename
            IFS='_' read -r db owner date time rest <<< "$filename"

            echo "$count) $db (Owner: $owner) - CONTENT ONLY"
            echo "   Date: $date $time | Size: $size"
            ((count++))
        fi
    done

    if [ ${#backups[@]} -eq 0 ]; then
        echo -e "${RED}No content backup files found in $BACKUP_DIR${NC}"
        read -p "Press Enter to continue..."
        return 1
    fi

    echo "0) Back to main menu"

    echo -n -e "\n${CYAN}Select content backup to restore: ${NC}"
    read choice

    # Validate input
    if ! [[ "$choice" =~ ^[0-9]+$ ]]; then
        echo -e "${RED}Invalid input! Please enter a number.${NC}"
        sleep 2
        return 1
    fi

    if [ "$choice" == "0" ]; then
        return 0
    fi

    if [ "$choice" -gt 0 ] && [ "$choice" -le ${#backups[@]} ]; then
        backup_file="${backups[$((choice-1))]}"
        
        # Extract database info
        filename=$(basename "$backup_file")
        IFS='_' read -r db owner date time rest <<< "$filename"

        echo -e "\n${YELLOW}Selected: $(basename "$backup_file")${NC}"
        echo -e "${CYAN}Target database: $db${NC}"
        echo -e "${RED}WARNING: This will INSERT data into existing database structure!${NC}"
        echo -e "${YELLOW}Make sure the target database structure exists before proceeding.${NC}"
        echo -n -e "${CYAN}Are you sure? (yes/no): ${NC}"
        read confirm

        if [ "$confirm" == "yes" ]; then
            echo -e "\n${CYAN}Restoring content to database: $db${NC}"

            # Check if database exists
            db_exists=$(PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres -t -A -c "SELECT 1 FROM pg_database WHERE datname = '$db';" 2>/dev/null)
            
            if [ "$db_exists" != "1" ]; then
                echo -e "${RED}✗ Database '$db' does not exist!${NC}"
                echo -e "${YELLOW}Please create the database structure first or use Migrate restore instead.${NC}"
            else
                # Execute the content restore
                PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" \
                    -d "$db" -f "$backup_file" 2>&1 | \
                    grep -v "NOTICE:" | grep -v "WARNING: no privileges"

                if [ ${PIPESTATUS[0]} -eq 0 ]; then
                    echo -e "\n${GREEN}✓ Content restored successfully to database: $db${NC}"
                else
                    echo -e "\n${RED}✗ Content restore completed with some errors.${NC}"
                    echo -e "${YELLOW}Note: Some errors are normal if data already exists.${NC}"
                fi
            fi
        else
            echo -e "${YELLOW}Content restore cancelled.${NC}"
        fi
    else
        echo -e "${RED}Invalid selection!${NC}"
    fi

    read -p "Press Enter to continue..."
}

# Connect to database function
connect_database() {
    clear
    echo -e "${MAGENTA}=== Connect to Database ===${NC}\n"

    echo -e "${CYAN}Fetching databases and their owners...${NC}\n"

    # List databases
    databases=()
    owners=()
    count=1

    while IFS='|' read -r db owner; do
        if [ ! -z "$db" ]; then
            databases+=("$db")
            owners+=("$owner")
            echo "$count) Database: $db | Owner: $owner"
            ((count++))
        fi
    done < <(list_databases_with_owners)

    if [ ${#databases[@]} -eq 0 ]; then
        echo -e "${RED}No databases found!${NC}"
        read -p "Press Enter to continue..."
        return 1
    fi

    echo "0) Back to main menu"

    echo -n -e "\n${CYAN}Select database to connect: ${NC}"
    read choice

    # Validate input
    if ! [[ "$choice" =~ ^[0-9]+$ ]]; then
        echo -e "${RED}Invalid input! Please enter a number.${NC}"
        sleep 2
        return 1
    fi

    if [ "$choice" == "0" ]; then
        return 0
    fi

    if [ "$choice" -gt 0 ] && [ "$choice" -le ${#databases[@]} ]; then
        db_name="${databases[$((choice-1))]}"
        db_owner="${owners[$((choice-1))]}"

        echo -e "\n${GREEN}Connecting to database: $db_name (Owner: $db_owner)${NC}"
        echo -e "${YELLOW}Type \\q to exit the database console${NC}\n"

        # Connect to the database
        PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d "$db_name"
    else
        echo -e "${RED}Invalid selection!${NC}"
    fi

    read -p "Press Enter to continue..."
}

# Remove database function
remove_database() {
    clear
    echo -e "${MAGENTA}=== Remove Database ===${NC}\n"

    echo -e "${CYAN}Fetching databases and their owners...${NC}\n"

    # List databases
    databases=()
    owners=()
    count=1

    while IFS='|' read -r db owner; do
        if [ ! -z "$db" ]; then
            databases+=("$db")
            owners+=("$owner")
            echo "$count) Database: $db | Owner: $owner"
            ((count++))
        fi
    done < <(list_databases_with_owners)

    if [ ${#databases[@]} -eq 0 ]; then
        echo -e "${RED}No databases found!${NC}"
        read -p "Press Enter to continue..."
        return 1
    fi

    echo "0) Back to main menu"

    echo -n -e "\n${CYAN}Select database to remove: ${NC}"
    read choice

    # Validate input
    if ! [[ "$choice" =~ ^[0-9]+$ ]]; then
        echo -e "${RED}Invalid input! Please enter a number.${NC}"
        sleep 2
        return 1
    fi

    if [ "$choice" == "0" ]; then
        return 0
    fi

    if [ "$choice" -gt 0 ] && [ "$choice" -le ${#databases[@]} ]; then
        db_name="${databases[$((choice-1))]}"
        db_owner="${owners[$((choice-1))]}"

        echo -e "\n${RED}⚠ WARNING: This will PERMANENTLY delete:${NC}"
        echo -e "${RED}  - Database: $db_name${NC}"
        echo -e "${RED}  - Owner: $db_owner (if not owner of other databases)${NC}"
        echo -e "${RED}  - All data, schemas, and objects in the database${NC}"
        echo -e "\n${RED}This action CANNOT be undone!${NC}"

        echo -n -e "\n${CYAN}Type 'DELETE $db_name' to confirm: ${NC}"
        read confirm

        if [ "$confirm" == "DELETE $db_name" ]; then
            echo -e "\n${YELLOW}Removing database and checking user...${NC}"

            # First, terminate all connections to the database
            echo "Terminating active connections..."
            PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres -c \
                "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname = '$db_name' AND pid <> pg_backend_pid();" 2>/dev/null

            # Drop the database
            echo "Dropping database..."
            PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres -c \
                "DROP DATABASE IF EXISTS \"$db_name\";" 2>/dev/null

            if [ $? -eq 0 ]; then
                echo -e "${GREEN}✓ Database '$db_name' removed successfully!${NC}"

                # Check if user owns other databases
                other_dbs=$(PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres -t -A -c \
                    "SELECT COUNT(*) FROM pg_database WHERE datdba = (SELECT usesysid FROM pg_user WHERE usename = '$db_owner');" 2>/dev/null)

                # Clean up the result (remove whitespace)
                other_dbs=$(echo "$other_dbs" | tr -d ' \t\n\r')

                if [ "$other_dbs" == "0" ]; then
                    # Drop user if not a superuser
                    if [ "$db_owner" != "postgres" ] && [ "$db_owner" != "$PG_USER" ]; then
                        echo "Checking and removing user..."

                        # Check for remaining dependencies first
                        echo "Checking for user dependencies..."
                        dependencies=$(PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres -t -A -c \
                            "SELECT COUNT(*) FROM pg_depend WHERE refobjid = (SELECT oid FROM pg_user WHERE usename = '$db_owner');" 2>/dev/null)
                        
                        dependencies=$(echo "$dependencies" | tr -d ' \t\n\r')
                        
                        if [ "$dependencies" != "0" ]; then
                            echo -e "${YELLOW}⚠ User '$db_owner' has $dependencies dependencies. Attempting cleanup...${NC}"
                            
                            # First, reassign owned objects to postgres
                            PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres -c \
                                "REASSIGN OWNED BY \"$db_owner\" TO postgres;" 2>/dev/null

                            # Drop owned objects
                            PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres -c \
                                "DROP OWNED BY \"$db_owner\" CASCADE;" 2>/dev/null
                        fi

                        # Now drop the user
                        drop_result=$(PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres -c \
                            "DROP USER IF EXISTS \"$db_owner\";" 2>&1)

                        if [ $? -eq 0 ]; then
                            echo -e "${GREEN}✓ User '$db_owner' removed successfully!${NC}"
                            
                            # Double-check for any remaining shared dependencies and clean them up
                            echo "Checking for any remaining shared dependencies..."
                            remaining_deps=$(PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres -t -A -c \
                                "SELECT COUNT(*) FROM pg_shdepend WHERE refobjid = (SELECT oid FROM pg_authid WHERE rolname = '$db_owner');" 2>/dev/null)
                            
                            remaining_deps=$(echo "$remaining_deps" | tr -d ' \t\n\r')
                            
                            if [ "$remaining_deps" != "0" ] && [ "$remaining_deps" != "" ]; then
                                echo -e "${YELLOW}Found $remaining_deps remaining shared dependencies. Cleaning up...${NC}"
                                PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres -c \
                                    "DELETE FROM pg_shdepend WHERE refobjid = (SELECT oid FROM pg_authid WHERE rolname = '$db_owner');" 2>/dev/null
                                echo -e "${GREEN}✓ Cleaned up remaining dependencies${NC}"
                            fi
                        else
                            echo -e "${YELLOW}⚠ User '$db_owner' could not be removed (may still have dependencies)${NC}"
                            echo -e "${CYAN}Attempting advanced cleanup...${NC}"
                            
                            # Check for shared dependencies (pg_shdepend)
                            echo "Checking for shared dependencies..."
                            shared_deps=$(PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres -t -A -c \
                                "SELECT COUNT(*) FROM pg_shdepend WHERE refobjid = (SELECT oid FROM pg_authid WHERE rolname = '$db_owner');" 2>/dev/null)
                            
                            shared_deps=$(echo "$shared_deps" | tr -d ' \t\n\r')
                            
                            if [ "$shared_deps" != "0" ] && [ "$shared_deps" != "" ]; then
                                echo -e "${YELLOW}Found $shared_deps shared dependencies. Cleaning up...${NC}"
                                
                                # Clean up shared dependencies
                                cleanup_result=$(PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres -c \
                                    "DELETE FROM pg_shdepend WHERE refobjid = (SELECT oid FROM pg_authid WHERE rolname = '$db_owner');" 2>&1)
                                
                                if [ $? -eq 0 ]; then
                                    echo -e "${GREEN}✓ Cleaned up $shared_deps shared dependencies${NC}"
                                    
                                    # Try dropping the user again
                                    echo "Attempting to remove user again..."
                                    final_drop=$(PGPASSWORD="${PGPASSWORD:-}" psql -h "$PG_HOST" -p "$PG_PORT" -U "$PG_USER" -d postgres -c \
                                        "DROP USER IF EXISTS \"$db_owner\";" 2>&1)
                                    
                                    if [ $? -eq 0 ]; then
                                        echo -e "${GREEN}✓ User '$db_owner' removed successfully after cleanup!${NC}"
                                    else
                                        echo -e "${RED}✗ User still could not be removed after cleanup${NC}"
                                        echo -e "${CYAN}Error: $final_drop${NC}"
                                    fi
                                else
                                    echo -e "${RED}✗ Failed to clean up shared dependencies${NC}"
                                    echo -e "${CYAN}Error: $cleanup_result${NC}"
                                fi
                            else
                                echo -e "${CYAN}No shared dependencies found.${NC}"
                                echo -e "${CYAN}Dependencies may include:${NC}"
                                echo -e "${CYAN}  - Active connections to other databases${NC}"
                                echo -e "${CYAN}  - Role memberships or inherited roles${NC}"
                                echo -e "${CYAN}  - Objects in other databases${NC}"
                                echo -e "${CYAN}  - System-level privileges${NC}"
                                echo -e "${CYAN}  - Manual intervention may be required${NC}"
                            fi
                        fi
                    else
                        echo -e "${YELLOW}⚠ User '$db_owner' is a system user and was not removed${NC}"
                    fi
                else
                    echo -e "${YELLOW}⚠ User '$db_owner' owns other databases and was not removed${NC}"
                fi
            else
                echo -e "${RED}✗ Failed to remove database!${NC}"
            fi
        else
            echo -e "${YELLOW}Removal cancelled.${NC}"
        fi
    else
        echo -e "${RED}Invalid selection!${NC}"
    fi

    read -p "Press Enter to continue..."
}

# Main script execution
main() {
    clear
    echo -e "${MAGENTA}========================================${NC}"
    echo -e "${MAGENTA}   PostgreSQL Backup & Restore Manager  ${NC}"
    echo -e "${MAGENTA}========================================${NC}\n"

    # Check for required tools first
    check_requirements

    # Check if running as root (recommended for /root/.pgbkre path)
    if [ "$EUID" -ne 0 ] && [ "$HOME" != "/root" ]; then
        echo -e "${YELLOW}Warning: Not running as root. Backup path will be adjusted.${NC}"
        BACKUP_DIR="$HOME/.pgbkre"
        CONFIG_FILE="$BACKUP_DIR/.pg_config"
        MASTER_KEY_FILE="$BACKUP_DIR/.master_key"
    fi

    # Create backup directory
    create_backup_dir
    
    # Ensure master key file has proper permissions
    if [ -f "$MASTER_KEY_FILE" ]; then
        chmod 600 "$MASTER_KEY_FILE"
    fi

    # Check for saved connection
    if load_connection; then
        echo -e "${GREEN}Found saved connection: $PG_HOST:$PG_PORT${NC}"
        echo -n -e "${CYAN}Use saved connection? (y/n): ${NC}"
        read use_saved

        if [ "$use_saved" != "y" ]; then
            detect_postgres
        else
            # Test saved connection
            if ! test_connection; then
                echo -e "${RED}Failed to connect with saved settings!${NC}"
                echo -e "${YELLOW}Please enter PostgreSQL password or set PGPASSWORD environment variable${NC}"
                detect_postgres
            fi
        fi
    else
        detect_postgres
    fi

    # Test connection before showing menu
    if ! test_connection; then
        echo -e "\n${YELLOW}Connection test failed. This could be due to:${NC}"
        echo -e "${YELLOW}  - Incorrect host/port/username${NC}"
        echo -e "${YELLOW}  - PostgreSQL server not running${NC}"
        echo -e "${YELLOW}  - Authentication issues${NC}"
        echo -e "\n${CYAN}You may need to set the PGPASSWORD environment variable:${NC}"
        echo -e "${CYAN}export PGPASSWORD='your_password'${NC}"
        echo -e "\n${YELLOW}Or the script will prompt for password when needed.${NC}"
        read -p "Press Enter to continue..."
    fi

    # Show main menu in a loop
    while true; do
        if ! show_main_menu; then
            echo -e "${YELLOW}Returning to main menu...${NC}"
            sleep 1
        fi
    done
}

# Run main function
main
