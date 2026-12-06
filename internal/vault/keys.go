package vault

import (
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/google/uuid"
	"github.com/yellowdking/GravitySSH-iOS/internal/models"
	"github.com/yellowdking/GravitySSH-iOS/internal/sshkey"
)

const maxSSHKeyNameRunes = 128

func sanitizeSSHKeyName(raw string) string {
	cleaned := strings.Map(func(r rune) rune {
		if r == 0 || r == '\r' || r == '\n' || r < 0x20 || r == 0x7f {
			return -1
		}
		return r
	}, raw)
	cleaned = strings.TrimSpace(cleaned)
	if runes := []rune(cleaned); len(runes) > maxSSHKeyNameRunes {
		cleaned = strings.TrimSpace(string(runes[:maxSSHKeyNameRunes]))
	}
	return cleaned
}

func normalizeKeyTypeBaseName(keyType string) string {
	kt := strings.ToLower(strings.TrimSpace(keyType))
	switch {
	case strings.Contains(kt, "ed25519"):
		return "ed25519"
	case strings.Contains(kt, "rsa"):
		return "rsa"
	case strings.Contains(kt, "ecdsa"):
		return "ecdsa"
	case strings.Contains(kt, "dsa"), strings.Contains(kt, "dss"):
		return "dsa"
	default:
		kt = strings.TrimPrefix(kt, "ssh-")
		if kt == "" {
			return "ed25519"
		}
		return kt
	}
}

func defaultGeneratedKeyName(keyType string, existingKeys []models.SSHKeyRecord) string {
	base := normalizeKeyTypeBaseName(keyType)
	used := make(map[string]bool, len(existingKeys))
	for _, k := range existingKeys {
		n := strings.ToLower(strings.TrimSpace(k.Name))
		if n != "" {
			used[n] = true
		}
	}
	if !used[base] {
		return base
	}
	for seq := 2; ; seq++ {
		cand := fmt.Sprintf("%s-%d", base, seq)
		if !used[strings.ToLower(cand)] {
			return cand
		}
	}
}

func (s *Store) keyUsageCountLocked(keyID string) int {
	if keyID == "" {
		return 0
	}
	count := 0
	for _, srv := range s.data.Servers {
		if srv.SSHKeyID == keyID {
			count++
		}
		if srv.JumpHost.SSHKeyID == keyID {
			count++
		}
	}
	return count
}

func (s *Store) ListSSHKeys() []models.SSHKeyMeta {
	s.mu.RLock()
	defer s.mu.RUnlock()

	usage := make(map[string]int)
	for _, srv := range s.data.Servers {
		if srv.SSHKeyID != "" {
			usage[srv.SSHKeyID]++
		}
		if srv.JumpHost.SSHKeyID != "" {
			usage[srv.JumpHost.SSHKeyID]++
		}
	}

	out := make([]models.SSHKeyMeta, 0, len(s.data.SSHKeys))
	for _, k := range s.data.SSHKeys {
		out = append(out, keyMetaFromRecord(k, usage[k.ID]))
	}
	return out
}

func (s *Store) GetSSHKeyInternal(id string) (*models.SSHKeyRecord, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	if s.closed {
		return nil, errVaultClosed
	}
	if s.locked {
		return nil, errVaultLocked
	}
	for _, k := range s.data.SSHKeys {
		if k.ID == id {
			cp := k
			return &cp, nil
		}
	}
	return nil, fmt.Errorf("SSH 密钥不存在: %s", id)
}

func (s *Store) ImportSSHKey(name, pemContent, passphrase, comment string) (models.SSHKeyMeta, error) {
	if s.isClosed() {
		return models.SSHKeyMeta{}, errVaultClosed
	}
	if s.IsLocked() {
		return models.SSHKeyMeta{}, errVaultLocked
	}
	parsed, err := sshkey.ParsePrivateKey(pemContent, passphrase)
	if err != nil {
		return models.SSHKeyMeta{}, err
	}
	name = sanitizeSSHKeyName(name)
	cleanComment := sshkey.SanitizeComment(comment)

	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed {
		return models.SSHKeyMeta{}, errVaultClosed
	}
	if s.locked {
		return models.SSHKeyMeta{}, errVaultLocked
	}
	if name == "" {
		name = defaultGeneratedKeyName(parsed.KeyType, s.data.SSHKeys)
	}
	rec := models.SSHKeyRecord{
		ID:            uuid.NewString(),
		Name:          name,
		KeyType:       parsed.KeyType,
		Fingerprint:   parsed.Fingerprint,
		PublicKey:     formatAuthorizedPubKey(parsed.PublicKey, cleanComment),
		PrivateKeyPEM: strings.TrimSpace(pemContent),
		Passphrase:    passphrase,
		Comment:       cleanComment,
		CreatedAt:     time.Now(),
	}
	prevKeys := cloneSSHKeys(s.data.SSHKeys)
	s.data.SSHKeys = append(s.data.SSHKeys, rec)
	if err := s.saveLocked(); err != nil {
		s.data.SSHKeys = prevKeys
		return models.SSHKeyMeta{}, err
	}
	return keyMetaFromRecord(rec, 0), nil
}

func (s *Store) GenerateSSHKey(name, algorithm, passphrase, comment string) (models.SSHKeyMeta, error) {
	if s.isClosed() {
		return models.SSHKeyMeta{}, errVaultClosed
	}
	if s.IsLocked() {
		return models.SSHKeyMeta{}, errVaultLocked
	}
	name = sanitizeSSHKeyName(name)
	comment = sshkey.SanitizeComment(comment)

	pemStr, parsed, err := sshkey.GenerateKeyPair(algorithm, comment, passphrase)
	if err != nil {
		return models.SSHKeyMeta{}, err
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed {
		return models.SSHKeyMeta{}, errVaultClosed
	}
	if s.locked {
		return models.SSHKeyMeta{}, errVaultLocked
	}
	if name == "" {
		name = defaultGeneratedKeyName(parsed.KeyType, s.data.SSHKeys)
	}
	rec := models.SSHKeyRecord{
		ID:            uuid.NewString(),
		Name:          name,
		KeyType:       parsed.KeyType,
		Fingerprint:   parsed.Fingerprint,
		PublicKey:     parsed.PublicKey,
		PrivateKeyPEM: pemStr,
		Passphrase:    passphrase,
		Comment:       comment,
		CreatedAt:     time.Now(),
	}
	prevKeys := cloneSSHKeys(s.data.SSHKeys)
	s.data.SSHKeys = append(s.data.SSHKeys, rec)
	if err := s.saveLocked(); err != nil {
		s.data.SSHKeys = prevKeys
		return models.SSHKeyMeta{}, err
	}
	return keyMetaFromRecord(rec, 0), nil
}

func (s *Store) RenameSSHKey(id, newName string) (models.SSHKeyMeta, error) {
	if s.isClosed() {
		return models.SSHKeyMeta{}, errVaultClosed
	}
	if s.IsLocked() {
		return models.SSHKeyMeta{}, errVaultLocked
	}
	id = strings.TrimSpace(id)
	cleanName := sanitizeSSHKeyName(newName)
	if cleanName == "" {
		return models.SSHKeyMeta{}, errors.New("密钥名称不能为空")
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed {
		return models.SSHKeyMeta{}, errVaultClosed
	}
	if s.locked {
		return models.SSHKeyMeta{}, errVaultLocked
	}
	for i := range s.data.SSHKeys {
		if s.data.SSHKeys[i].ID == id {
			prevKeys := cloneSSHKeys(s.data.SSHKeys)
			s.data.SSHKeys[i].Name = cleanName
			if err := s.saveLocked(); err != nil {
				s.data.SSHKeys = prevKeys
				return models.SSHKeyMeta{}, err
			}
			return keyMetaFromRecord(s.data.SSHKeys[i], s.keyUsageCountLocked(id)), nil
		}
	}
	return models.SSHKeyMeta{}, fmt.Errorf("SSH 密钥不存在: %s", id)
}

func keyMetaFromRecord(rec models.SSHKeyRecord, usageCount int) models.SSHKeyMeta {
	return models.SSHKeyMeta{
		ID:            rec.ID,
		Name:          rec.Name,
		KeyType:       rec.KeyType,
		Fingerprint:   rec.Fingerprint,
		PublicKey:     rec.PublicKey,
		HasPassphrase: rec.Passphrase != "",
		Comment:       rec.Comment,
		UsageCount:    usageCount,
		CreatedAt:     rec.CreatedAt,
	}
}

func (s *Store) DeleteSSHKey(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed {
		return errVaultClosed
	}
	if s.locked {
		return errVaultLocked
	}
	for i, k := range s.data.SSHKeys {
		if k.ID == id {
			prevKeys := cloneSSHKeys(s.data.SSHKeys)
			prevServers := cloneServers(s.data.Servers)
			s.data.SSHKeys = append(s.data.SSHKeys[:i], s.data.SSHKeys[i+1:]...)
			for j := range s.data.Servers {
				if s.data.Servers[j].SSHKeyID == id {
					s.data.Servers[j].SSHKeyID = ""
					if s.data.Servers[j].AuthType == models.AuthKey || s.data.Servers[j].AuthType == models.AuthBoth {
						s.data.Servers[j].AuthType = models.AuthPassword
					}
				}
				if s.data.Servers[j].JumpHost.SSHKeyID == id {
					s.data.Servers[j].JumpHost.SSHKeyID = ""
					if s.data.Servers[j].JumpHost.AuthType == models.AuthKey || s.data.Servers[j].JumpHost.AuthType == models.AuthBoth {
						s.data.Servers[j].JumpHost.AuthType = models.AuthPassword
					}
				}
			}
			if err := s.saveLocked(); err != nil {
				s.data.SSHKeys = prevKeys
				s.data.Servers = prevServers
				return err
			}
			return nil
		}
	}
	return nil
}
