import secrets
import qrcode
import socket

class QRCode:
    def __init__(self, taille=6, intervalle=5):
        self.taille = taille
        self.intervalle = intervalle
        self.current_key = ""
        self.name_connexion = self.pc_name()

    def pc_name(self):
        return "AegisLock-" + socket.gethostname()

    def generate_random_key(self, taille=6):
        # PIN cryptographiquement sûr : secrets utilise os.urandom (CSPRNG OS).
        self.current_key = "".join(str(secrets.randbelow(10)) for _ in range(taille))
        return self.current_key

    def generate_qr_code(self):
        key = self.generate_random_key(self.taille)
        data = f"{self.name_connexion}:{key}"

        qr = qrcode.QRCode(version=1, box_size=10, border=5)
        qr.add_data(data)
        qr.make(fit=True)

        img = qr.make_image(fill='black', back_color='white')
        img.save("qr_code.png")
        return data
