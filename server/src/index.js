require('dotenv').config();

const express = require('express');
const cors = require('cors');
const morgan = require('morgan');

const { errorHandler } = require('./middleware/errorHandler');
const prisma = require('./db');
const { startPendingPaymentSweeper } = require('./lib/premiumPayment');
const { startPaymentDispatcher } = require('./lib/paymentDispatch');
const { startReminderScheduler } = require('./lib/reminders');
const { defaultResolver } = require('./lib/streamResolver');

const app = express();
app.set('trust proxy', 1);

app.use(cors({ origin: true, credentials: false }));
app.use(express.json());
app.use(morgan('dev'));

app.use(require('./routes/health.routes'));
app.use(require('./routes/stream.routes'));
app.use(require('./routes/auth.routes'));
app.use(require('./routes/settings.routes'));
app.use(require('./routes/channels.routes'));
app.use(require('./routes/schedule.routes'));
app.use(require('./routes/carousel.routes'));
app.use(require('./routes/pricing.routes'));
app.use(require('./routes/offers.routes'));
app.use(require('./routes/devices.routes'));
app.use(require('./routes/subscriptions.routes'));
app.use(require('./routes/notifications.routes'));
app.use(require('./routes/reminders.routes'));
app.use('/api/partner', require('./routes/partner.routes'));
app.use(require('./routes/payments.routes'));

app.use((req, res) => {
  res.status(404).json({ error: 'Not found' });
});

app.use(errorHandler);

const port = process.env.PORT || 4000;
app.listen(port, () => {
  console.log(`leotena-server listening on :${port}`);
  startPaymentDispatcher();
  startPendingPaymentSweeper();
  startReminderScheduler();
  defaultResolver.startPrewarmer(() =>
    prisma.channel.findMany({ where: { active: true }, orderBy: { sortOrder: 'asc' } })
  );
});
