import io,sys,os,datetime
from PIL import Image,ImageDraw,ImageFont
from reportlab.pdfgen import canvas
from reportlab.lib.utils import ImageReader
import pikepdf
from pikepdf import Name,Dictionary,Array,String
out=sys.argv[1]; large=int(sys.argv[2]) if len(sys.argv)>2 else 300; os.makedirs(out,exist_ok=True)
def font(sz):
    for p in ['/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf','/System/Library/Fonts/Supplemental/Arial.ttf']:
        if os.path.exists(p): return ImageFont.truetype(p,sz)
def scan(lines,w=1275,h=1650,q=80):
    im=Image.new('L',(w,h),250); d=ImageDraw.Draw(im)
    for i,t in enumerate(lines): d.text((120,300+i*80),t,font=font(40),fill=20)
    b=io.BytesIO(); im.save(b,'JPEG',quality=q); b.seek(0); return ImageReader(b)
def base(path):
    c=canvas.Canvas(path,pagesize=(612,792)); c.setTitle('Third party'); c.setAuthor('Tester')
    for n in (1,2,3):
        c.drawImage(scan([f'Scanned paragraph number {n}','Quarterly figures and remarks']),0,0,612,792)
        c.bookmarkPage(f'p{n}',fit='XYZ',left=0,top=650); c.addOutlineEntry(f'Chapter {n}',f'p{n}',0)
        if n==3: c.addOutlineEntry('Section 3.1','p3',1)
        if n==1:
            c.linkRect('', 'p3',(60,300,200,320)); c.linkURL('https://example.com/x',(60,270,200,290))
            f=c.acroForm
            f.textfield(name='client',value='Jordan Example',x=60,y=200,width=200,height=24,borderStyle='solid',fontSize=14)
            f.checkbox(name='agree',checked=True,x=300,y=200,size=20)
            f.radio(name='r',value='a',selected=True,x=350,y=200); f.radio(name='r',value='b',x=390,y=200)
        c.showPage()
    c.save()
b=os.path.join(out,'base.pdf'); base(b)
with pikepdf.open(b) as pdf:
    p=pdf.pages[0]
    ap=pdf.make_stream(b'q 1 0 0 RG 3 w 2 2 176 46 re S BT /F 24 Tf 1 0 0 rg 14 16 Td (CONFIDENTIAL) Tj ET Q')
    ap.Type=Name.XObject; ap.Subtype=Name.Form; ap.BBox=Array([0,0,180,50])
    ap.Resources=Dictionary(Font=Dictionary(F=Dictionary(Type=Name.Font,Subtype=Name.Type1,BaseFont=Name('/Helvetica-Bold'))))
    stamp=pdf.make_indirect(Dictionary(Type=Name.Annot,Subtype=Name.Stamp,Rect=Array([350,680,530,730]),F=4,Name=Name('/Confidential'),AP=Dictionary(N=ap),T=String('Rev')))
    hl=pdf.make_indirect(Dictionary(Type=Name.Annot,Subtype=Name.Highlight,Rect=Array([57,620,330,645]),QuadPoints=Array([57,645,330,645,57,620,330,620]),C=Array([1,1,0]),F=4,T=String('A'),Contents=String('check this'),NM=String('h1')))
    pop=pdf.make_indirect(Dictionary(Type=Name.Annot,Subtype=Name.Popup,Rect=Array([400,560,560,640]),Parent=hl)); hl.Popup=pop
    rep=pdf.make_indirect(Dictionary(Type=Name.Annot,Subtype=Name.Text,Rect=Array([57,620,77,640]),IRT=hl,T=String('B'),Contents=String('agreed'),F=30))
    p.Annots.extend([stamp,hl,pop,rep])
    p2=pdf.pages[1]; p2.Rotate=90; p2.CropBox=Array([30,40,590,760])
    pdf.pages[2].UserUnit=2
    pdf.Root.PageLabels=Dictionary(Nums=Array([0,Dictionary(S=Name.r),1,Dictionary(S=Name.D)]))
    pdf.save(os.path.join(out,'thirdparty.pdf'))
    perm=pikepdf.Permissions(extract=True,modify_other=False)
    pdf.save(os.path.join(out,'owneronly.pdf'),encryption=pikepdf.Encryption(owner='own',user='',R=6,allow=perm))
    pdf.save(os.path.join(out,'nocopy.pdf'),encryption=pikepdf.Encryption(owner='own',user='',R=6,allow=pikepdf.Permissions(extract=False)))
# hostile outline: every node's children and siblings loop
with pikepdf.open(b) as pdf:
    a=pdf.make_indirect(Dictionary(Title=String('A'))); z=pdf.make_indirect(Dictionary(Title=String('B')))
    for n,o in ((a,z),(z,a)): n.First=a; n.Last=z; n.Next=o; n.Count=2; n.Dest=Array([pdf.pages[0].obj,Name.Fit])
    root=pdf.make_indirect(Dictionary(Type=Name.Outlines,First=a,Last=z,Count=2)); a.Parent=z.Parent=root; pdf.Root.Outlines=root
    pdf.save(os.path.join(out,'loop.pdf'))
with pikepdf.open(b) as pdf:
    for p in pdf.pages: p.MediaBox=Array([0,0,14400,3]); 
    pdf.pages[1].MediaBox=Array([0,0,1000000000,1000000000])
    pdf.save(os.path.join(out,'shapes.pdf'))
raw=open(b,'rb').read(); open(os.path.join(out,'truncated.pdf'),'wb').write(raw[:len(raw)*2//3])
os.remove(b)
# signed
from pyhanko.sign import signers,fields
from pyhanko.pdf_utils.incremental_writer import IncrementalPdfFileWriter
from cryptography import x509; from cryptography.x509.oid import NameOID
from cryptography.hazmat.primitives.asymmetric import rsa; from cryptography.hazmat.primitives import hashes,serialization
k=rsa.generate_private_key(65537,2048); n=x509.Name([x509.NameAttribute(NameOID.COMMON_NAME,'Test Signer')]); t=datetime.datetime(2026,1,1)
cert=x509.CertificateBuilder().subject_name(n).issuer_name(n).public_key(k.public_key()).serial_number(5).not_valid_before(t).not_valid_after(t+datetime.timedelta(3650)).sign(k,hashes.SHA256())
from cryptography.hazmat.primitives.serialization import pkcs12
pf=os.path.join(out,'k.p12'); open(pf,'wb').write(pkcs12.serialize_key_and_certificates(b's',k,cert,None,serialization.BestAvailableEncryption(b'x')))
s=signers.SimpleSigner.load_pkcs12(pf,passphrase=b'x'); os.remove(pf)
base(b)
with open(b,'rb') as f, open(os.path.join(out,'signed.pdf'),'wb') as o:
    w=IncrementalPdfFileWriter(f)
    fields.append_signature_field(w,fields.SigFieldSpec('Sig1',box=(330,300,560,360),on_page=0))
    signers.PdfSigner(signers.PdfSignatureMetadata(field_name='Sig1'),signer=s).sign_pdf(w,output=o)
os.remove(b)
c=canvas.Canvas(os.path.join(out,'large.pdf'),pagesize=(612,792))
for i in range(1,large+1):
    c.drawImage(scan([f'Large document page {i}']+[f'Line {j} of ordinary scanned body text' for j in range(1,13)]),0,0,612,792); c.showPage()
c.save()
